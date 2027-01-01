import AppKit
@preconcurrency import ScreenCaptureKit

enum ShotError: String, Error {
  case invalid = "选区无效，请重新拖选"
  case size = "截图超过 5000 万像素，请缩小选区"
  case changed = "显示器已变化，请重新截图"
  case windowChanged = "窗口已变化或无法读取，请重新选择窗口"
  case picker = "无法选取窗口，请重新打开窗口选择器"
  case overlayUnavailable = "截图浮层未能显示，请重新截图"
}

struct ShotGeometry: Equatable {
  let source: CGRect
  let width: Int
  let height: Int
  init(selection: CGRect, display: CGSize, scale: CGFloat) throws {
    let bounds = CGRect(origin: .zero, size: display)
    let rect = selection.standardized
    guard scale.isFinite, scale > 0, display.width.isFinite, display.height.isFinite,
      display.width > 0, display.height > 0, !rect.isNull, !rect.isInfinite,
      !rect.isEmpty, bounds.contains(rect)
    else { throw ShotError.invalid }
    // Round edges in physical pixels. Point rounding expands odd pixel selections on Retina.
    let x = (rect.minX * scale).rounded()
    let y = ((display.height - rect.maxY) * scale).rounded()
    let w = (rect.maxX * scale).rounded() - x
    let h = ((display.height - rect.minY) * scale).rounded() - y
    guard x.isFinite, y.isFinite, w.isFinite, h.isFinite else { throw ShotError.invalid }
    source = CGRect(x: x / scale, y: y / scale, width: w / scale, height: h / scale)
    guard w >= 1, h >= 1, w * h <= 50_000_000 else { throw ShotError.size }
    width = Int(w)
    height = Int(h)
  }
}

enum ShotTarget: Sendable {
  case region(ShotArea, RegionAction)
  case picker
  case windows([WindowSurface], [ShotDisplay])
}

@MainActor final class ShotSelection: NSObject, SCContentSharingPickerObserver {
  private let escape = SelectionEscape()
  private(set) var history = MarkHistory()
  private(set) var selectedTool: Ink?
  private(set) var requiresCrop = false
  private(set) var snappedWindow: WindowSurface?
  fileprivate var frozen: Task<SelectionStill, Error>?

  func transfer(_ view: RegionView, action: RegionAction) throws {
    // Scroll starts its own live stream after the user removed the marks.
    // Do not replay any still-frame edits, even those in the redo stack.
    if action == .scroll {
      guard view.marks.isEmpty else { throw ShotError.changed }
      history = MarkHistory()
      frozen = nil
      requiresCrop = false
      selectedTool = nil
      return
    }
    history = view.selectionHistory
    frozen = view.takeStillTask()
    guard !history.hasInkHistory || frozen != nil else { throw ShotError.changed }
    requiresCrop = view.requiresCrop
    selectedTool = view.tool
  }
  private var panels = [Popup]()
  private var completion: CheckedContinuation<SCContentFilter, Error>?
  private var areaCompletion: CheckedContinuation<ShotTarget, Error>?
  private var observingPicker = false
  private var presentationCheck: Task<Void, Never>?
  private var readingDelayedFrame = false

  @objc private func checkRegionPresentation() {
    guard areaCompletion != nil, !readingDelayedFrame else { return }
    // Start one check per burst. An opening frame or a Space transition can
    // temporarily leave the panels offscreen, but must never strand selection.
    guard presentationCheck == nil else { return }
    presentationCheck = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
      guard let self else { return }
      self.presentationCheck = nil
      guard self.areaCompletion != nil, !self.readingDelayedFrame else { return }
      let onScreen = Set(WindowSurface.onScreenRows().compactMap {
        $0[kCGWindowNumber as String] as? CGWindowID
      })
      guard !self.panels.contains(where: {
        $0.isVisible && $0.isOnActiveSpace && !$0.ignoresMouseEvents
          && CGWindowID(exactly: $0.windowNumber).map(onScreen.contains) == true
      }) else { return }
      self.fail(ShotError.overlayUnavailable)
    }
  }

  private func observe() {
    NotificationCenter.default.addObserver(
      self, selector: #selector(cancel), name: NSApplication.didChangeScreenParametersNotification,
      object: nil)
    for event in [
      NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
      NSWorkspace.activeSpaceDidChangeNotification,
    ] {
      NSWorkspace.shared.notificationCenter.addObserver(
        self, selector: #selector(cancel), name: event, object: nil)
    }
  }
  fileprivate func clean() {
    presentationCheck?.cancel()
    presentationCheck = nil
    readingDelayedFrame = false
    escape.stop()
    NotificationCenter.default.removeObserver(self)
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    for panel in panels {
      (panel.contentView as? RegionView)?.discardStill(keepOpening: false)
      panel.orderOut(nil)
      panel.makeFirstResponder(nil)
      panel.contentView = nil
      panel.isReleasedWhenClosed = false
      panel.close()
    }
    panels.removeAll()
    if observingPicker {
      let picker = SCContentSharingPicker.shared
      picker.remove(self)
      picker.isActive = false
      observingPicker = false
    }
  }
  @objc private func cancel() { fail(CancellationError()) }
  // The Carbon Escape registration and Popup.sendEvent can pre-empt keyDown.
  // Give editing (including marked input text) first refusal on both routes.
  private func escapePressed() {
    let panel = panels.first(where: \.isKeyWindow)
      ?? panels.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
    if (panel?.contentView as? RegionView)?.handleLocalEscape() == true { return }
    cancel()
  }
  private func fail(_ error: Error) {
    let a = areaCompletion
    let w = completion
    areaCompletion = nil
    completion = nil
    clean()
    a?.resume(throwing: error)
    w?.resume(throwing: error)
  }
  private static func visibleWindows() -> [WindowSurface] {
    let workspace = NSApp.windows.first {
      $0 is Popup && $0.isVisible && $0.level == .normal && $0.title == "七巧"
    }?.windowNumber
    let owners = Set(NSWorkspace.shared.runningApplications.compactMap { app in
      app.isTerminated || app.isHidden ? nil : app.processIdentifier
    })
    // Only the workspace can be selected from our process. Never target
    // private history, selection panels or other transient utility windows.
    return WindowSurface.visible(owners: owners).filter {
      $0.pid != getpid() || Int($0.number) == workspace
    }
  }

  func region(
    previous: ShotArea?, options: ShotOptions, reselect: Bool = false,
    mode: Capture.Mode = .area, menuVisible: Bool = false, collecting: Bool = false,
    didCopyInPlace: ((Int) -> Void)? = nil
  ) async throws -> ShotTarget {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { token in
        areaCompletion = token
        snappedWindow = nil
        history = MarkHistory()
        requiresCrop = false
        selectedTool = nil
        escape.start { [weak self] in self?.escapePressed() }
        observe()
        let multiple = !collecting && !reselect && (mode == .windows || (mode == .area && options.preset == .free))
        let displays = NSScreen.screens.compactMap { ShotDisplay.read($0) }
        let windows = options.snap || multiple ? Self.visibleWindows() : []
        var choice = WindowShotChoice(windows: windows)
        if mode == .windows && !displays.contains(where: { !choice.targets(on: $0).isEmpty }) {
          fail(ShotError.windowChanged)
          return
        }
        var restoredPanel: Popup?
        // The opening frame is read before any panel takes the pointer or key
        // focus: the application under an interactive panel closes its tooltip
        // or hover card before the pixels are read.
        let opensFrozen = mode != .windows && options.delay == 0
        var focusedPanel: Popup?
        @MainActor func thaw(_ panel: Popup, _ view: RegionView?, selection: ShotSelection) {
          // A frozen start waits here until the view has read its opening frame.
          guard let view, !view.awaitsOpeningFrame else { return }
          panel.ignoresMouseEvents = false
          view.updateHover(at: view.convert(panel.mouseLocationOutsideOfEventStream, from: nil),
                           flags: NSEvent.modifierFlags)
          guard panel === focusedPanel else { return }
          focusedPanel = nil
          guard !selection.panels.contains(where: {
            $0 !== panel && $0.isVisible && $0.isOnActiveSpace && $0.isKeyWindow
          }) else { return }
          panel.makeKeyAndOrderFront(nil)
          // Space transitions can swallow the first order-front. Retry the same
          // panel once, never reopen after Escape or steal another selection.
          Task { @MainActor [weak selection, weak panel] in
            try? await Task.sleep(for: .milliseconds(160))
            guard let selection, let panel, selection.areaCompletion != nil,
              selection.panels.contains(where: { $0 === panel }),
              !selection.panels.contains(where: { $0.isVisible && $0.isOnActiveSpace && $0.isKeyWindow }),
              !PreviewDisplays.pausedNow else { return }
            panel.orderFrontRegardless()
            panel.makeKeyAndOrderFront(nil)
          }
        }
        for screen in NSScreen.screens {
          guard let display = ShotDisplay.read(screen) else { continue }
          let panel = Popup(
            contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false, screen: screen)
          panels.append(panel)
          NotificationCenter.default.addObserver(
            self, selector: #selector(checkRegionPresentation),
            name: NSWindow.didChangeOcclusionStateNotification, object: panel)
          panel.animationBehavior = .none
          panel.hasShadow = false
          panel.isOpaque = false
          panel.backgroundColor = .clear
          panel.hidesOnDeactivate = false
          panel.level = .screenSaver
          panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
          panel.dismissAction = { [weak self] in self?.escapePressed() }
          let view = RegionView(frame: CGRect(origin: .zero, size: screen.frame.size))
          view.collecting = collecting
          view.didCopyInPlace = didCopyInPlace
          panel.acceptsMouseMovedEvents = true
          let candidates = options.snap && mode != .windows
            ? windows.compactMap { window in display.candidate(window).map { (window, $0) } } : []
          view.suggestions = candidates.map { $0.1 }
          view.cancelled = { [weak self] in self?.cancel() }
          view.configureCapture(
            on: display, previous: previous, options: options, reselect: reselect
          ) { [weak self] in
            guard let self, let token = self.areaCompletion else { return }
            self.areaCompletion = nil
            self.clean()
            token.resume(returning: .picker)
          }
          if multiple {
            view.windowsOnly = mode == .windows
            if view.windowsOnly {
              view.fixedPixels = nil
              view.previous = nil
              view.windowPicker = nil
            }
            view.windowTargets = choice.targets(on: display)
            view.verifyWindowHit = { [weak self] id, point in
              guard let self, self.areaCompletion != nil else { return false }
              guard display.current,
                choice.matches(id, at: point, on: display, current: Self.visibleWindows())
              else {
                self.fail(ShotError.windowChanged)
                return false
              }
              return true
            }
            view.toggleWindow = { [weak self] id in
              guard let self, self.areaCompletion != nil else { return }
              choice.toggle(id)
              for overlay in self.panels.compactMap({ $0.contentView as? RegionView }) {
                overlay.rect = .zero
                overlay.chosenWindows = choice.ids
              }
            }
            view.confirmWindows = { [weak self] in
              guard let self, let token = self.areaCompletion, !choice.ids.isEmpty else { return }
              let selected = choice.selected
              guard selected.count == choice.ids.count, displays.allSatisfy({ $0.current }) else {
                self.fail(ShotError.windowChanged)
                return
              }
              self.areaCompletion = nil
              self.clean()
              token.resume(returning: .windows(selected, displays))
            }
          }
          if reselect {
            if !view.rect.isEmpty { restoredPanel = panel }
            view.beganSelection = { [weak self, weak view] in
              guard let self else { return }
              for other in self.panels.compactMap({ $0.contentView as? RegionView })
              where other !== view && !other.rect.isEmpty {
                other.rect = .zero
              }
            }
          }
          let finish: (CGRect, RegionAction) -> Void = { [weak self, weak view] rect, action in
            guard let self, let token = self.areaCompletion else { return }
            do {
              guard let view, display.current else { throw ShotError.changed }
              let area = try ShotArea(rect, on: display, pixelScale: view.outputScale)
              if mode == .area, !reselect, let index = view.snappedIndex {
                self.snappedWindow = candidates[index].0
              }
              try self.transfer(view, action: action)
              self.areaCompletion = nil
              self.clean()
              token.resume(returning: .region(area, action))
            } catch { self.fail(error) }
          }
          view.selected = { finish($0, .annotate) }
          if mode == .area && !reselect { view.action = finish }
          panel.contentView = view
          panel.makeFirstResponder(view)
          panel.setFrame(screen.frame, display: true)
          if opensFrozen { panel.ignoresMouseEvents = true }
          panel.orderFrontRegardless()
          if mode != .windows {
            let id = CGWindowID(panel.windowNumber)
            view.stillDisplay = display
            view.freezeFailed = { [weak self] in self?.fail($0) }
            view.openingFrameRead = { [weak self, weak panel, weak view] in
              // A selection that ended before the frame arrived stays closed.
              guard let self, let panel, self.areaCompletion != nil,
                self.panels.contains(where: { $0 === panel }) else { return }
              thaw(panel, view, selection: self)
            }
            let captureFrame: (Int?) async throws -> SelectionStill = { index in
              let target = mode == .area && !reselect && !menuVisible ? index.map { candidates[$0].0 } : nil
              return try await SelectionStill.capture(on: display, target: target, displays: displays,
                shadow: options.windowShadow, excluding: id)
            }
            if !collecting, mode == .area, !reselect {
              view.copyInPlace = { request in
                guard display.current else { throw ShotError.changed }
                let still: SelectionStill
                if let frozen = request.frozen {
                  still = try await frozen.value
                } else {
                  guard !request.history.hasInkHistory else { throw ShotError.changed }
                  // A delayed selection has no opening frame. Respect its timer
                  // while retaining the selection and its edit history.
                  try await ShotCountdown.wait(seconds: options.delay, on: screen)
                  still = try await captureFrame(request.index)
                }
                try Task.checkCancellation()
                guard display.current else { throw ShotError.changed }
                return try await request.png(from: still, on: display, shadow: options.shadow)
              }
            }
            if mode == .area, !reselect, !menuVisible {
              view.plannedWindowScale = { index in
                guard candidates.indices.contains(index) else { return nil }
                let plan = try? WindowShotPlan(windows: [candidates[index].0], displays: displays,
                                               shadow: options.windowShadow)
                return plan?.tiles.map { $0.display.scale }.max()
              }
            }
            if options.delay > 0, mode == .area, !reselect {
              view.delayedFrame = { [weak self, weak panel] index in
                guard let self, let panel, self.areaCompletion != nil else { throw CancellationError() }
                self.readingDelayedFrame = true
                for overlay in self.panels { overlay.orderOut(nil) }
                defer {
                  self.readingDelayedFrame = false
                  if self.areaCompletion != nil {
                    for overlay in self.panels { overlay.orderFrontRegardless() }
                    panel.makeKeyAndOrderFront(nil)
                    self.checkRegionPresentation()
                  }
                }
                try await ShotCountdown.wait(seconds: options.delay, on: screen)
                let frame = try await captureFrame(index)
                try Task.checkCancellation()
                guard self.areaCompletion != nil, display.current else { throw ShotError.changed }
                return frame
              }
            } else if options.delay == 0 {
              view.freeze = captureFrame
              view.freezeOpeningFrame()
              // A slow read must never leave a panel that ignores the pointer.
              Task { @MainActor [weak view] in
                do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
                view?.openingFrameTimedOut()
              }
            }
          }
        }
        guard let first = panels.first else {
          fail(ShotError.changed)
          return
        }
        // Return and arrow keys must act on the restored area even when the
        // editor that initiated reselection is on another display.
        focusedPanel = restoredPanel ?? panels.first { $0.frame.contains(NSEvent.mouseLocation) } ?? first
        thaw(focusedPanel ?? first, focusedPanel?.contentView as? RegionView, selection: self)
        checkRegionPresentation()
      }
    } onCancel: {
      Task { @MainActor in self.cancel() }
    }
  }
  func window() async throws -> SCContentFilter {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { token in
        completion = token
        observe()
        let picker = SCContentSharingPicker.shared
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = [.singleWindow]
        configuration.allowsChangingSelectedContent = false
        picker.defaultConfiguration = configuration
        picker.add(self)
        observingPicker = true
        picker.isActive = true
        picker.present(using: .window)
      }
    } onCancel: {
      Task { @MainActor in self.cancel() }
    }
  }
  nonisolated func contentSharingPicker(
    _ picker: SCContentSharingPicker, didCancelFor stream: SCStream?
  ) {
    Task { @MainActor in self.cancel() }
  }
  nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
    Task { @MainActor in self.fail(ShotError.picker) }
  }
  nonisolated func contentSharingPicker(
    _ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?
  ) {
    Task { @MainActor in
      guard let token = self.completion else { return }
      self.completion = nil
      token.resume(returning: filter)
    }
  }
}

enum ShotOutput {
  case image(CGImage, ShotArea?, RegionAction, MarkHistory, Ink?)
  case scroll(ShotArea)
}

extension Capture {
  @MainActor static func take(
    _ mode: Mode, previous: ShotArea?, options: ShotOptions, reselect: Bool = false,
    menuStill: MenuStill? = nil, collecting: Bool = false,
    didCopyInPlace: ((Int) -> Void)? = nil
  ) async throws
    -> ShotOutput
  {
    try Task.checkCancellation()
    let menuPanel = menuStill?.show()
    defer { menuPanel?.close() }
    let selection = ShotSelection()
    defer { selection.clean() }
    let filter: SCContentFilter
    let config = SCStreamConfiguration()
    config.showsCursor = false
    config.pixelFormat = kCVPixelFormatType_32BGRA
    let geometry: ShotGeometry
    let area: ShotArea?
    var action: RegionAction = .annotate
    switch mode {
    case .screen:
      guard
        let display = NSScreen.screens.compactMap({ ShotDisplay.read($0) })
          .first(where: { $0.id == CGMainDisplayID() })
      else { throw ShotError.changed }
      area = try ShotArea(CGRect(origin: .zero, size: display.frame.size), on: display)
    case .window: area = nil
    case .area, .windows, .text, .qr:
      switch try await selection.region(
        previous: previous, options: options, reselect: reselect, mode: mode,
        menuVisible: menuPanel != nil, collecting: collecting, didCopyInPlace: didCopyInPlace)
      {
      case .region(let selected, let choice):
        if choice == .scroll { return .scroll(selected) }
        area = selected
        action = choice
      case .picker: area = nil
      case .windows(let windows, let displays):
        try Task.checkCancellation()
        let monitor = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
        try await ShotCountdown.wait(seconds: options.delay, on: monitor)
        let image = try await WindowShotCapture.take(
          windows: windows, displays: displays, shadow: options.windowShadow)
        try Task.checkCancellation()
        return .image(image, nil, .annotate, MarkHistory(), nil)
      }
    }
    try Task.checkCancellation()
    if let area, let frozen = selection.frozen {
      selection.frozen = nil
      let still = try await withTaskCancellationHandler { try await frozen.value } onCancel: { frozen.cancel() }
      guard area.display.current else { throw ShotError.changed }
      let image = try await still.output(area, history: selection.history, adjusted: selection.requiresCrop,
                                         immediate: action == .copy || action == .pin)
      if still.window {
        let history = selection.history.forEditor(content: CGSize(width: image.width, height: image.height), padding: 0)
        return .image(image, area, action, history, selection.selectedTool)
      }
      return try await finishRegion(image, mode: mode, area: area, options: options, action: action, selection: selection)
    }
    if let area {
      let monitor = NSScreen.screens.first { ShotDisplay.read($0) == area.display }
      guard let monitor else { throw ShotError.changed }
      try await ShotCountdown.wait(seconds: options.delay, on: monitor)
      if let target = selection.snappedWindow, menuPanel == nil {
        // Keep a delayed, resized selection bound to its original window.
        // Reading the display instead could silently include a different app.
        let displays = NSScreen.screens.compactMap { ShotDisplay.read($0) }
        guard area.display.current else { throw ShotError.changed }
        let still = try await SelectionStill.capture(on: area.display, target: target,
          displays: displays, shadow: options.windowShadow, excluding: 0)
        let image = try await still.output(area, history: selection.history, adjusted: selection.requiresCrop,
                                           immediate: action == .copy || action == .pin)
        let history = selection.history.forEditor(content: CGSize(width: image.width, height: image.height), padding: 0)
        return .image(image, area, action, history, selection.selectedTool)
      }
      let content = try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: true)
      guard area.display.current,
        let display = content.displays.first(where: { $0.displayID == area.display.id })
      else { throw ShotError.changed }
      geometry = area.geometry
      let batchWindows = ShotBatchWindows.overlayIDs
      filter = SCContentFilter(
        display: display,
        excludingWindows: content.windows.filter {
          $0.owningApplication?.processID == getpid()
            && ($0.windowLayer == Int(CGWindowLevelForKey(.screenSaverWindow)) || batchWindows.contains($0.windowID))
        })
      config.sourceRect = geometry.source
    } else {
      filter = try await selection.window()
      guard filter.style == .window else { throw ShotError.picker }
      try await ShotCountdown.wait(seconds: options.delay, on: NSScreen.main)
      let size = CGRect(origin: .zero, size: filter.contentRect.size).integral.size
      geometry = try ShotGeometry(
        selection: CGRect(origin: .zero, size: size), display: size,
        scale: CGFloat(filter.pointPixelScale))
      config.ignoreShadowsSingleWindow = !options.windowShadow
      config.backgroundColor = CGColor.clear
    }
    config.width = geometry.width
    config.height = geometry.height
    try Task.checkCancellation()
    let image = try await SCScreenshotManager.captureImage(
      contentFilter: filter, configuration: config)
    try Task.checkCancellation()
    guard area?.display.current != false, image.width == geometry.width,
      image.height == geometry.height
    else { throw ShotError.changed }
    return try await finishRegion(image, mode: mode, area: area, options: options, action: action, selection: selection)
  }

  @MainActor private static func finishRegion(_ image: CGImage, mode: Mode, area: ShotArea?,
    options: ShotOptions, action: RegionAction, selection: ShotSelection) async throws -> ShotOutput {
    let shadow = mode == .area && area != nil && options.shadow && action != .text && action != .qr
    let history = selection.history.forEditor(content: CGSize(width: image.width, height: image.height),
      padding: shadow ? CGFloat(ShotShadow.margin) : 0)
    let result = shadow ? try await ShotShadow.render(image, rectangular: true) : image
    return .image(result, mode == .screen ? nil : area, action, history, selection.selectedTool)
  }

  static func regionCanvas(_ image: CGImage, marks original: [Mark], shadow: Bool) async throws
    -> (image: CGImage, marks: [Mark])
  {
    let result = shadow ? try await ShotShadow.render(image, rectangular: true) : image
    let history = MarkHistory(marks: original).forEditor(
      content: CGSize(width: image.width, height: image.height), padding: shadow ? CGFloat(ShotShadow.margin) : 0)
    return (result, history.marks)
  }
}

extension RegionView.CopyRequest {
  func png(from still: SelectionStill, on display: ShotDisplay, shadow: Bool) async throws -> Data {
    let area = try ShotArea(rect, on: display, pixelScale: scale)
    let image = try await still.output(area, history: history, adjusted: adjusted, immediate: true)
    let canvas = try await Capture.regionCanvas(image, marks: history.marks, shadow: !still.window && shadow)
    return try await Flatten.png(canvas.image, marks: canvas.marks, storage: .delivery)
  }
}

// A single frame per active selection, shared by the overlay and the output.
// The display frame stays in Quartz coordinates until the final pixel crop.
struct SelectionStill: Sendable {
  let image: CGImage
  let canvas: CGRect
  let scale: CGFloat
  let window: Bool
  var segments: [WindowShotPlan.Segment] = []

  @MainActor static func capture(on display: ShotDisplay, target: WindowSurface?,
    displays: [ShotDisplay], shadow: Bool, excluding panel: CGWindowID) async throws -> Self {
    try Task.checkCancellation()
    guard display.current else { throw ShotError.changed }
    if let target {
      let plan = try WindowShotPlan(windows: [target], displays: displays, shadow: shadow)
      let canvas = plan.tiles.reduce(CGRect.null) { box, tile in
        box.union(tile.source.offsetBy(dx: tile.display.quartz.minX, dy: tile.display.quartz.minY))
      }
      var segments = [WindowShotPlan.Segment]()
      let image = try await WindowShotCapture.take(windows: [target], displays: displays,
        shadow: shadow, preview: { segments = $0 })
      return Self(image: image, canvas: canvas, scale: plan.tiles.map { $0.display.scale }.max() ?? display.scale,
        window: true, segments: segments)
    }
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    try Task.checkCancellation()
    guard let monitor = content.displays.first(where: { $0.displayID == display.id })
    else { throw ShotError.changed }
    // A fast confirmation may already have closed the panel.
    let batchWindows = ShotBatchWindows.overlayIDs
    let overlays = content.windows.filter {
      $0.owningApplication?.processID == getpid() &&
        ($0.windowID == panel || $0.windowLayer == NSWindow.Level.screenSaver.rawValue
          || batchWindows.contains($0.windowID))
    }
    let filter = SCContentFilter(display: monitor, excludingWindows: overlays)
    filter.includeMenuBar = true
    let config = SCStreamConfiguration()
    let geometry = try ShotArea(CGRect(origin: .zero, size: display.frame.size), on: display).geometry
    config.width = geometry.width
    config.height = geometry.height
    config.showsCursor = false
    config.pixelFormat = kCVPixelFormatType_32BGRA
    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    guard display.current, image.width == geometry.width, image.height == geometry.height else { throw ShotError.changed }
    return Self(image: image, canvas: display.quartz, scale: display.scale, window: false)
  }

  func frame(on display: ShotDisplay) -> CGRect {
    CGRect(x: canvas.minX - display.quartz.minX, y: display.quartz.maxY - canvas.maxY,
      width: canvas.width, height: canvas.height)
  }

  func crop(_ area: ShotArea) throws -> CGImage {
    let source = area.geometry.source.offsetBy(dx: area.display.quartz.minX - canvas.minX,
                                               dy: area.display.quartz.minY - canvas.minY)
    let x = (source.minX * scale).rounded(), y = (source.minY * scale).rounded()
    let box = CGRect(x: x, y: y, width: (source.maxX * scale).rounded() - x,
                     height: (source.maxY * scale).rounded() - y)
    guard CGRect(x: 0, y: 0, width: image.width, height: image.height).contains(box),
      let crop = image.cropping(to: box) else { throw ShotError.changed }
    return box.size == CGSize(width: image.width, height: image.height) ? image : crop
  }

  func output(_ area: ShotArea, history: MarkHistory, adjusted: Bool, immediate: Bool = false) async throws -> CGImage {
    // A future redo still uses the editable window rectangle, not the full
    // composited window (which may include a shadow or another display).
    try await output(area, marked: adjusted || history.hasInkHistory || history.hasCropHistory, immediate: immediate)
  }

  @concurrent func output(_ area: ShotArea, marked: Bool, immediate: Bool = false) async throws -> CGImage {
    try Task.checkCancellation()
    if window && !marked { return image }
    let crop = try crop(area)
    if crop === image { return image }
    // The immediate PNG writer consumes strips while the capture is still
    // alive. Detach only for a long-lived destination such as the editor.
    if immediate { return crop }
    // CGImage.cropping retains the full display. Detach before entering the editor.
    guard let result = Flatten.image(crop, marks: []) else { throw ShotError.size }
    return result
  }
}
