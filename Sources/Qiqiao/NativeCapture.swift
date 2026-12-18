import AppKit
@preconcurrency import ScreenCaptureKit

enum ShotError: String, Error {
  case invalid = "选区无效，请重新拖选"
  case size = "截图超过 5000 万像素，请缩小选区"
  case changed = "显示器已变化，请重新截图"
  case windowChanged = "窗口已变化或无法读取，请重新选择窗口"
  case picker = "无法选取窗口，请重新打开窗口选择器"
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
  private(set) var marks: [Mark] = []
  private(set) var selectedTool: Ink?
  private(set) var snappedWindow: WindowSurface?
  fileprivate var frozen: Task<SelectionStill, Error>?
  private var panels = [Popup]()
  private var completion: CheckedContinuation<SCContentFilter, Error>?
  private var areaCompletion: CheckedContinuation<ShotTarget, Error>?
  private var observingPicker = false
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
    mode: Capture.Mode = .area, menuVisible: Bool = false
  ) async throws -> ShotTarget {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { token in
        areaCompletion = token
        snappedWindow = nil
        marks = []
        selectedTool = nil
        escape.start { [weak self] in self?.cancel() }
        observe()
        let multiple = !reselect && (mode == .windows || (mode == .area && options.preset == .free))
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
          panel.animationBehavior = .none
          panel.hasShadow = false
          panel.isOpaque = false
          panel.backgroundColor = .clear
          panel.hidesOnDeactivate = false
          panel.level = .screenSaver
          panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
          panel.dismissAction = { [weak self] in self?.cancel() }
          let view = RegionView(frame: CGRect(origin: .zero, size: screen.frame.size))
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
              guard display.current else { throw ShotError.changed }
              let area = try ShotArea(rect, on: display)
              if mode == .area, !reselect, let index = view?.snappedIndex {
                self.snappedWindow = candidates[index].0
              }
              if action != .scroll {
                self.frozen = view?.stillTask
                view?.stillTask = nil
              }
              self.marks = view?.marks ?? []
              self.selectedTool = view?.tool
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
            if options.delay == 0 {
              view.freeze = captureFrame
              view.freezeOpeningFrame()
              // A slow read must never leave a panel that ignores the pointer.
              Task { @MainActor [weak view] in
                do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
                view?.openingFrameTimedOut()
              }
            } else if mode == .area && !reselect {
              // A preview must never replace the frame taken after the countdown.
              view.delayedPreview = captureFrame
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
  case image(CGImage, ShotArea?, RegionAction, [Mark], Ink?)
  case scroll(ShotArea)
}

extension Capture {
  @MainActor static func take(
    _ mode: Mode, previous: ShotArea?, options: ShotOptions, reselect: Bool = false,
    menuStill: MenuStill? = nil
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
        previous: previous, options: options, reselect: reselect, mode: mode, menuVisible: menuPanel != nil)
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
        return .image(image, nil, .annotate, [], nil)
      }
    }
    try Task.checkCancellation()
    if let area, let frozen = selection.frozen {
      selection.frozen = nil
      let still = try await withTaskCancellationHandler { try await frozen.value } onCancel: { frozen.cancel() }
      guard area.display.current else { throw ShotError.changed }
      let image = try await still.output(area, marked: !selection.marks.isEmpty)
      if still.window { return .image(image, area, action, selection.marks, selection.selectedTool) }
      return try await finishRegion(image, mode: mode, area: area, options: options, action: action, selection: selection)
    }
    if let area {
      let monitor = NSScreen.screens.first { ShotDisplay.read($0) == area.display }
      guard let monitor else { throw ShotError.changed }
      try await ShotCountdown.wait(seconds: options.delay, on: monitor)
      if let target = selection.snappedWindow, menuPanel == nil {
        // Capture only the chosen window, including obscured parts. Marks
        // are normalized to the highlighted portion on the active display.
        let displays = NSScreen.screens.compactMap { ShotDisplay.read($0) }
        guard area.display.current else { throw ShotError.changed }
        let image = try await WindowShotCapture.take(
          windows: [target], displays: displays,
          shadow: options.windowShadow && selection.marks.isEmpty,
          limitTo: selection.marks.isEmpty ? nil : area.display)
        return .image(image, area, action, selection.marks, selection.selectedTool)
      }
      let content = try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: true)
      guard area.display.current,
        let display = content.displays.first(where: { $0.displayID == area.display.id })
      else { throw ShotError.changed }
      geometry = area.geometry
      filter = SCContentFilter(
        display: display,
        excludingWindows: content.windows.filter {
          $0.owningApplication?.processID == getpid()
            && $0.windowLayer == Int(CGWindowLevelForKey(.screenSaverWindow))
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
    let result =
      mode == .area && area != nil && options.shadow && action != .text && action != .qr
      ? try await ShotShadow.render(image) : image
    var marks = selection.marks
    if result.width != image.width || result.height != image.height {
      let size = CGSize(width: image.width, height: image.height)
      let margin = CGFloat(ShotShadow.margin)
      for i in marks.indices {
        marks[i].strokeReference = marks[i].strokeReference ?? Mark.baseThickness(size)
        marks[i].points = marks[i].points.map {
          CGPoint(x: ($0.x * size.width + margin) / CGFloat(result.width),
                  y: ($0.y * size.height + margin) / CGFloat(result.height))
        }
      }
    }
    return .image(result, mode == .screen ? nil : area, action, marks, selection.selectedTool)
  }
}

// A single frame per active selection, shared by the overlay and the output.
// The display frame stays in Quartz coordinates until the final pixel crop.
struct SelectionStill: Sendable {
  let image: CGImage
  let canvas: CGRect
  let scale: CGFloat
  let window: Bool

  @MainActor static func capture(on display: ShotDisplay, target: WindowSurface?,
    displays: [ShotDisplay], shadow: Bool, excluding panel: CGWindowID) async throws -> Self {
    try Task.checkCancellation()
    guard display.current else { throw ShotError.changed }
    if let target {
      let plan = try WindowShotPlan(windows: [target], displays: displays, shadow: shadow)
      let canvas = plan.tiles.reduce(CGRect.null) { box, tile in
        box.union(tile.source.offsetBy(dx: tile.display.quartz.minX, dy: tile.display.quartz.minY))
      }
      let image = try await WindowShotCapture.take(windows: [target], displays: displays, shadow: shadow)
      return Self(image: image, canvas: canvas, scale: plan.tiles.map { $0.display.scale }.max() ?? display.scale, window: true)
    }
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    try Task.checkCancellation()
    guard let monitor = content.displays.first(where: { $0.displayID == display.id })
    else { throw ShotError.changed }
    // A fast confirmation may already have closed the panel.
    let overlays = content.windows.filter {
      $0.owningApplication?.processID == getpid() &&
        ($0.windowID == panel || $0.windowLayer == NSWindow.Level.screenSaver.rawValue)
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

  @concurrent func frosted(_ area: ShotArea, masks: [Mark]) async throws -> CGImage? {
    try Task.checkCancellation()
    // Downsample the slice directly. Only the small pixel grid survives this task.
    return await Flatten.preview(try crop(area), masks: masks)
  }

  @concurrent func output(_ area: ShotArea, marked: Bool) async throws -> CGImage {
    try Task.checkCancellation()
    if window && !marked { return image }
    let crop = try crop(area)
    if crop === image { return image }
    let box = CGRect(x: 0, y: 0, width: crop.width, height: crop.height)
    // CGImage.cropping retains the full display. Detach before entering the editor.
    guard let context = CGContext(data: nil, width: crop.width, height: crop.height,
      bitsPerComponent: 8, bytesPerRow: 0, space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ShotError.size }
    context.setBlendMode(.copy)
    context.draw(crop, in: CGRect(origin: .zero, size: box.size))
    guard let result = context.makeImage() else { throw ShotError.size }
    return result
  }
}
