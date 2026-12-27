import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

enum ScrollDelivery {
  struct Unreadable: LocalizedError {
    var errorDescription: String? { "系统无法读取这张长图，请裁切后重试" }
  }

  // ImageIO may report a complete file and a single frame while declining
  // the raster at extreme dimensions. Ask for a lazy image as well as its
  // dimensions, without decoding a second full copy into a bitmap.
  static func verify(_ data: Data, width: Int, height: Int, type: UTType = .png) throws {
    try Task.checkCancellation()
    let options = [kCGImageSourceShouldCache: false, kCGImageSourceShouldCacheImmediately: false] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, options),
      CGImageSourceGetType(source) as String? == type.identifier,
      CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == 1,
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
      props[kCGImagePropertyPixelWidth] as? Int == width, props[kCGImagePropertyPixelHeight] as? Int == height,
      let image = CGImageSourceCreateImageAtIndex(source, 0, options),
      image.width == width, image.height == height, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    else { throw Unreadable() }
    try Task.checkCancellation()
  }

  @concurrent static func png(_ canvas: ScrollCanvas) async throws -> Data {
    guard let width = canvas.last?.width else { throw StitchError.render }
    let data = try await canvas.png()
    try verify(data, width: width, height: canvas.height)
    return data
  }
}

extension Model {
  func longCapture(keepWorkspace: Bool = false) {
    guard !busy, !revealEditor(),
      let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
    else { return }
    guard requestShotAccess() else { return }
    busy = true
    reclaimAfterCapture = true
    shotResult.close()
    hideForShot(keepWorkspace)
    toolNotice.finishCapture()
    let session = LongCapture(model: self, screen: screen)
    scrolling = session
    session.selectRegion()
  }
}

@MainActor @Observable final class LongCapture: NSObject {
  private weak var model: Model?
  private let screen: NSScreen
  private let originalDisplay: ShotDisplay?
  private let locate: @MainActor (CGPoint, Set<CGWindowID>) -> ScrollTarget?
  private let escape = SelectionEscape()
  private let panel: Popup
  var quiet: Bool { model?.reduced == true }
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var frames: ScrollFrames?
  @ObservationIgnored private var streamAccess: (@MainActor () -> Bool)?
  @ObservationIgnored private var completion: Task<Void, Never>?
  @ObservationIgnored private var movement = 0
  @ObservationIgnored private var lastMovement: ContinuousClock.Instant?
  @ObservationIgnored private var lastProcessed: ContinuousClock.Instant?
  @ObservationIgnored private var foreground: pid_t?
  @ObservationIgnored private var driverTask: Task<Void, Never>?
  @ObservationIgnored private var previewTask: Task<Void, Never>?
  private var preview: NSPanel?
  private var outline: NSPanel?
  private(set) var limited = false

  static func selectionPanel(screen: CGRect, selection: CGRect) -> NSPanel {
    let window = NSPanel(contentRect: screen, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    window.animationBehavior = .none
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.ignoresMouseEvents = true
    window.hidesOnDeactivate = false
    window.level = .screenSaver
    window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
    window.sharingType = .none
    let view = NSView(frame: CGRect(origin: .zero, size: screen.size))
    view.wantsLayer = true
    let local = selection.offsetBy(dx: -screen.minX, dy: -screen.minY)
    let mask = CAShapeLayer()
    mask.frame = view.bounds
    let path = CGMutablePath()
    path.addRect(view.bounds)
    path.addRect(local)
    mask.path = path
    mask.fillRule = .evenOdd
    mask.fillColor = NSColor.black.withAlphaComponent(0.22).cgColor
    view.layer?.addSublayer(mask)
    let edge = CAShapeLayer()
    edge.frame = view.bounds
    edge.path = CGPath(rect: local.insetBy(dx: 1, dy: 1), transform: nil)
    edge.fillColor = nil
    edge.strokeColor = NSColor.systemOrange.cgColor
    edge.lineWidth = 2
    view.layer?.addSublayer(edge)
    window.contentView = view
    return window
  }
  private var selection = CGRect.zero
  private var target: ScrollTarget?
  private var center = CGPoint.zero
  private(set) var automatic = false
  private(set) var upward = false
  private var region = CGRect.zero
  private(set) var stitch = ScrollCanvas()
  private(set) var reconnecting = false
  private var interruptedFrame = false
  private var detached = false
  // Reattaching the outline does not release the window identity. A second
  // window from the same application can have a matching scroll seam.
  private var requireOriginal = false
  private(set) var restoring = false
  @ObservationIgnored private var inactive = Set<Notification.Name>()
  @ObservationIgnored private var pauseRevision: UInt64 = 0
  @ObservationIgnored private var validateTailTarget = false
  @ObservationIgnored private var missedTail = false
  var partial: Bool { limited || reconnecting || interruptedFrame || detached }
  // A drain has exactly one start, shared by the matcher and the timeout.
  private var drainStarted: ContinuousClock.Instant?
  private static let tailQuiet = Duration.milliseconds(90)
  var draining: Bool { drainStarted != nil }
  private(set) var paused = false
  private(set) var exporting = false
  private(set) var hint = "正在获取首帧…"
  init(model: Model, screen: NSScreen,
       locate: @escaping @MainActor (CGPoint, Set<CGWindowID>) -> ScrollTarget? = ScrollTarget.at) {
    self.model = model
    self.screen = screen
    self.locate = locate
    originalDisplay = ShotDisplay.read(screen)
    panel = Popup(
      contentRect: CGRect(x: 0, y: 0, width: 500, height: 56), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: true)
    super.init()
    panel.animationBehavior = .none
    panel.isReleasedWhenClosed = false
    panel.hasShadow = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hidesOnDeactivate = false
    panel.level = .screenSaver
    panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
    panel.dismissAction = { [weak self] in self?.close() }
    NotificationCenter.default.addObserver(
      self, selector: #selector(interrupted(_:)),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    for name in [
      NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
      NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.screensDidWakeNotification,
      NSWorkspace.sessionDidBecomeActiveNotification,
    ] {
      NSWorkspace.shared.notificationCenter.addObserver(
        self, selector: #selector(interrupted(_:)), name: name, object: nil)
    }
  }
  // Stop capture immediately. Never draw the old overlay over another space,
  // and never discard already joined rows merely because a display vanished.
  @objc func interrupted(_ notification: Notification) {
    guard model?.scrolling === self else { return }
    switch notification.name {
    case NSWorkspace.screensDidWakeNotification:
      guard inactive.remove(NSWorkspace.screensDidSleepNotification) != nil else { return }
    case NSWorkspace.sessionDidBecomeActiveNotification:
      guard inactive.remove(NSWorkspace.sessionDidResignActiveNotification) != nil else { return }
    case NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification:
      inactive.insert(notification.name)
    default: break
    }
    guard stitch.count > 0 else { close("屏幕或桌面发生变化，已停止长截图"); return }
    completion?.cancel()
    completion = nil
    exporting = false
    drainStarted = nil
    validateTailTarget = false
    missedTail = false
    detached = true
    requireOriginal = true
    pause("已保留截图，回原窗口继续或导出")
    hidePreview()
    outline?.close()
    outline = nil
    panel.orderOut(nil)
    guard !selection.isEmpty, inactive.isEmpty,
          let visible = (NSScreen.screens.first { ShotDisplay.read($0) == originalDisplay } ?? NSScreen.main)?.visibleFrame
    else { return }
    let area = visible.intersects(selection) ? selection : visible
    panel.setFrame(captureToolbarFrame(selection: area, available: visible, size: panel.frame.size), display: false)
    panel.orderFrontRegardless()
  }

  private var originalTargetVisible: Bool {
    guard inactive.isEmpty, originalDisplay?.current == true, let target else { return false }
    return windowAtCenter() == target
  }
  func selectRegion() {
    escape.start { [weak self] in self?.close() }
    let view = RegionView(frame: CGRect(origin: .zero, size: screen.frame.size))
    view.configureLongCapture(scale: screen.backingScaleFactor)
    view.selected = { [weak self] rect in self?.start(rect) }
    panel.contentView = view
    panel.setFrame(screen.frame, display: true)
    panel.orderFrontRegardless()
    panel.makeKeyAndOrderFront(nil)
  }
  func start(_ rect: CGRect) {
    escape.stop()
    region = CGRect(
      x: rect.minX, y: screen.frame.height - rect.maxY, width: rect.width, height: rect.height)
    let visible = screen.visibleFrame
    selection = rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
    panel.makeFirstResponder(nil)
    panel.contentView = nil
    let controls = captureToolbarFrame(selection: selection, available: visible,
                                       size: CGSize(width: 500, height: 56))
    panel.setFrame(controls, display: false)
    panel.contentView = NSHostingView(rootView: LongControls(session: self))
    panel.isMovableByWindowBackground = true
    panel.hasShadow = true
    if !panel.isVisible { panel.orderFrontRegardless() }
    outline = Self.selectionPanel(screen: screen.frame, selection: selection)
    outline?.order(.below, relativeTo: panel.windowNumber)
    center = CGPoint(
      x: screen.frame.minX + rect.midX,
      y: CGDisplayBounds(CGMainDisplayID()).height - screen.frame.minY - rect.midY)
    // Bind while the user's selection is still current. A later content
    // query must never choose a different window under the same coordinates.
    guard let originalDisplay, let selected = windowAtCenter(),
      selected.bounds.contains(region.offsetBy(dx: originalDisplay.quartz.minX, dy: originalDisplay.quartz.minY))
    else { close("请在同一个窗口内选择要滚动的区域"); return }
    target = selected
    requireOriginal = true
    resume()
  }
  private func hidePreview() {
    previewTask?.cancel()
    previewTask = nil
    (preview?.contentView as? ScrollPreview)?.show(nil)
    preview?.contentView = nil
    preview?.close()
    preview = nil
  }

  private func updatePreview() {
    guard !selection.isEmpty, stitch.last != nil, !exporting, !detached else { return }
    // Coalesce redraws, never the frames consumed by the matcher. Let an in-flight
    // render finish so continuous scrolling cannot starve the preview.
    guard previewTask == nil else { return }
    previewTask = Task { [weak self] in
      if self?.preview != nil { try? await Task.sleep(for: .milliseconds(65)) }
      guard !Task.isCancelled, let self, let last = self.stitch.last else { return }
      let snapshot = stitch
      defer {
        if !Task.isCancelled {
          previewTask = nil
          if snapshot.height != stitch.height || snapshot.count != stitch.count { updatePreview() }
        }
      }
      guard let image = try? await snapshot.overview(), !Task.isCancelled else { return }
      let frame = ScrollPreviewPlacement(selection: selection, screen: screen.visibleFrame,
        controls: panel.frame, aspect: CGFloat(snapshot.height) / CGFloat(last.width)).frame
      let window = preview ?? NSPanel(contentRect: frame,
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      if preview == nil {
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.hasShadow = true
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.level = .screenSaver
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.sharingType = .none
        preview = window
      }
      let view: ScrollPreview
      if let existing = window.contentView as? ScrollPreview {
        view = existing
      } else {
        view = ScrollPreview(frame: CGRect(origin: .zero, size: frame.size))
        window.contentView = view
      }
      view.show(image)
      window.setFrame(frame, display: true)
      // Mark the same document extent as the thumbnail. A subsequent render
      // will pick up growth that occurred while this one was in flight.
      let current = snapshot.height == stitch.height ? stitch : snapshot
      view.mark(position: current.position, rows: last.height, total: current.height)
      if !window.isVisible { window.order(.below, relativeTo: panel.windowNumber) }
    }
  }

  private static let alignmentHint = "未接上，往回滚到已截区域"

  func collect(_ image: CGImage, valid: () -> Bool) async throws -> Bool {
    try await collect(height: image.height, update: { try await stitch.adding(image) }, valid: valid)
  }

  private func collect(height: Int, update: () async throws -> ScrollCanvas,
    valid: () -> Bool) async throws -> Bool {
    let updated: ScrollCanvas
    do {
      updated = try await update()
    } catch StitchError.ambiguous {
      try Task.checkCancellation()
      guard valid() else { return false }
      restoring = false
      if draining && !missedTail {
        // A return to the previous viewport only proves that *this* frame
        // fits. It cannot recover an unseen excursion after Copy was clicked.
        missedTail = true
        pauseRevision &+= 1
      }
      reconnecting = true
      stopDriver()
      hint = Self.alignmentHint
      throw StitchError.ambiguous
    }
    try Task.checkCancellation()
    guard valid() else { return false }
    if restoring { hint = "已接上，可继续滚动" }
    restoring = false
    if detached {
      detached = false
      if !selection.isEmpty {
        outline = Self.selectionPanel(screen: screen.frame, selection: selection)
        outline?.order(.below, relativeTo: panel.windowNumber)
        updatePreview()
      }
    }
    if !missedTail && (reconnecting || interruptedFrame) {
      reconnecting = false
      interruptedFrame = false
      hint = "已接上，可继续滚动"
    }
    guard updated.last !== stitch.last else {
      if updated.stationaryPixels != stitch.stationaryPixels { stitch = updated }
      return false
    }
    let grew = updated.height > stitch.height
    stitch = updated
    if grew { updatePreview() }
    else {
      (preview?.contentView as? ScrollPreview)?.mark(position: stitch.position, rows: height, total: stitch.height)
    }
    movement &+= 1
    if !automatic && !draining {
      hint = grew ? "继续滚动，或复制长图" : "已在图中，滚过边缘可续接"
    }
    return true
  }

  #if PREVIEW_FIXTURES
    static func verifyLongCopy() async throws {
      let model = Model()
      guard let screen = NSScreen.main else { throw StitchError.render }
      let session = LongCapture(model: model, screen: screen)
      model.scrolling = session
      let board = NSPasteboard.withUniqueName()
      defer { session.close(); model.shotResult.close(); board.releaseGlobally() }
      _ = try session.alignmentPreview()
      await session.finish(.copy(ShotClipboard(board)))?.value
      guard let png = board.data(forType: .png), let rep = NSBitmapImageRep(data: png),
        rep.pixelsWide == 520, rep.pixelsHigh == 400, model.editing == nil, model.scrolling == nil
      else { throw StitchError.render }
      print("long sandbox=1 privateBoard=1 png=520x400 editor=0")
      let revision = board.changeCount
      model.shotResult.shelveCopiedShot()
      await model.contentTask?.value
      guard board.changeCount == revision, model.shelf.urls.count == 1,
        let file = model.shelf.urls.first, try Data(contentsOf: file) == png,
        model.deck.snapshotForStorage(includingContent: true).files.isEmpty
      else { throw StitchError.render }
      print("shot-shelf sandbox=1 png=exact board=unchanged archive=excluded")
    }

    func alignmentPreview(active: Bool = false) throws -> NSView {
      let sample = ImageRenderer(
        content: VStack(alignment: .leading, spacing: 12) {
          Text("行程安排").font(.largeTitle.bold())
          ForEach(["抵达车站", "沿湖漫步", "参观展览"], id: \.self) { title in
            Label(title, systemImage: "circle").font(.title2)
          }
        }.padding(18).frame(width: 260, height: 250).foregroundStyle(Color.ink).background(Color.studioPanel))
      sample.scale = 2
      guard let first = sample.cgImage?.cropping(to: CGRect(x: 0, y: 0, width: 520, height: 400))
      else { throw StitchError.render }
      _ = try stitch.append(first)
      if active {
        automatic = true
        upward = true
        hint = "正在自动向上滚动"
      } else {
        reconnecting = true
        pause("未接上，继续后往回滚动")
      }
      return NSHostingView(rootView: LongControls(session: self))
    }
  #endif
  private func stopDriver() {
    driverTask?.cancel()
    driverTask = nil
    automatic = false
    if model?.scrolling === self { model?.wheel.setLongCaptureBypass(false) }
  }

  func pause(_ reason: String) {
    pauseRevision &+= 1
    if restoring { restoring = false; interruptedFrame = true }
    stopDriver()
    task?.cancel()
    task = nil
    frames = nil
    streamAccess = nil
    paused = true
    hint = reason
  }

  private func recordingAccessLost() {
    guard stitch.count > 0 else { close("录屏权限已关闭"); return }
    interruptedFrame = true
    pause("已保留截图，录屏授权后点继续")
  }

  func undo() {
    guard !draining, !exporting, stitch.canUndo else { return }
    guard stitch.undo() else { pause("撤回失败，已保留长图，可重试"); return }
    limited = false
    pause("已撤回，点继续可续接")
    reconnecting = false
    interruptedFrame = false
    updatePreview()
  }

  func stopAtLimit() {
    limited = true
    reconnecting = false
    pause(stitch.limitHint)
  }

  private func windowAtCenter() -> ScrollTarget? {
    let overlays = Set([outline, preview].compactMap { panel -> CGWindowID? in
      guard let panel, panel.ignoresMouseEvents, panel.windowNumber > 0 else { return nil }
      return CGWindowID(panel.windowNumber)
    })
    return locate(center, overlays)
  }

  private var canSendInput: Bool {
    guard let foreground, CGPreflightPostEventAccess() else { return false }
    return NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground
  }

  private func canDrive() -> Bool {
    guard let target, canSendInput else { return false }
    return windowAtCenter() == target
  }

  private func drive(upward: Bool) {
    guard automatic, driverTask == nil, frames != nil, stitch.count > 0 else { return }
    driverTask = Task { @MainActor in
      var driver = ScrollDriver()
      var previous = movement
      while !Task.isCancelled, automatic {
        guard CGPreflightScreenCaptureAccess() else { recordingAccessLost(); return }
        guard !reconnecting, canDrive(), let target else {
          interruptedFrame = true
          pause("窗口或权限已变化，已暂停")
          return
        }
        let action = driver.next(moved: movement != previous)
        previous = movement
        switch action {
        case .advance:
          guard let event = ScrollDriver.event(center: center, height: region.height,
            upward: upward, target: target, lineMode: driver.lineMode)
          else { stopDriver(); hint = "无法自动滚动，请手动滚动"; return }
          guard ScrollDriver.post(event, to: target, current: windowAtCenter) else {
            interruptedFrame = true
            pause("滚动已暂停，确认窗口后继续")
            return
          }
          hint = upward ? "正在自动向上滚动" : "正在自动向下滚动"
        case .wait:
          hint = "等待页面更新…"
        case .stop:
          stopDriver()
          hint = "页面未移动，可手动滚动"
          return
        }
        do {
          try await Task.sleep(for: .milliseconds(400))
          // A smooth wheel pulse can produce an entire burst. Wait for the
          // matcher (including permission and window checks) before sending
          // more motion. Freeze the watermark so a caret cannot starve us.
          if let feed = frames, let watermark = feed.lastReceived {
            while lastProcessed.map({ $0 < watermark }) ?? true {
              guard frames === feed, automatic else { return }
              try await Task.sleep(for: .milliseconds(16))
            }
          }
        } catch { return }
      }
    }
  }

  func resume(auto: Bool = false, upward: Bool = false) {
    guard !limited, !exporting, !draining, model?.scrolling === self else { return }
    guard !requireOriginal || originalTargetVisible else {
      interruptedFrame = true
      hint = "未找到原窗口，可编辑或复制部分"
      return
    }
    stopDriver()
    if auto {
      guard !reconnecting else { hint = Self.alignmentHint; return }
      // Retry an unresolved initial lookup after the selection panel has
      // settled, but never retarget a running capture to a different window.
      let candidate = windowAtCenter()
      if target == nil { target = candidate }
      guard let target, candidate == target else {
        hint = "请将选区中心对准原窗口"
        return
      }
      guard CGPreflightPostEventAccess() || CGRequestPostEventAccess() else {
        hint = "自动滚动需要辅助功能权限"
        return
      }
      guard model?.scrolling === self else { return }
      foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
    }
    self.upward = upward
    automatic = auto
    paused = false
    model?.wheel.setLongCaptureBypass(auto)
    if frames == nil && stitch.count > 0 { restoring = true }
    hint = stitch.count == 0 ? "正在获取首帧…" : restoring ? "正在恢复采集…" :
      reconnecting ? Self.alignmentHint : "上下滚动，截好后点复制"
    // Switching direction or returning to the wheel must not tear down the
    // screen stream. Intermediate frames are needed for overlapping seams.
    if frames != nil {
      if auto { drive(upward: upward) }
      return
    }
    task?.cancel()
    task = Task {
      do {
        try Task.checkCancellation()
        guard let selected = target, let originalDisplay, originalTargetVisible else {
          throw ShotError.windowChanged
        }
        let content = try await SCShareableContent.excludingDesktopWindows(
          true, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        guard CGPreflightScreenCaptureAccess(), originalTargetVisible,
          let display = content.displays.first(where: { $0.displayID == originalDisplay.id }),
          display.frame == originalDisplay.quartz else { throw ShotError.windowChanged }
        let config = SCStreamConfiguration()
        config.sourceRect = region
        config.width = Int(region.width * screen.backingScaleFactor)
        config.height = Int(region.height * screen.backingScaleFactor)
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        let (feed, stream) = try await ScrollFrames.capture(selected, display: display, windows: content.windows,
                                                             configuration: config)
        guard !Task.isCancelled, model?.scrolling === self else { feed.stop(stream); return }
        guard originalTargetVisible else { feed.stop(stream); throw ShotError.windowChanged }
        listen(to: feed, selected: selected, allowed: { CGPreflightScreenCaptureAccess() },
               onStop: { feed.stop(stream) })
      } catch {
        guard !Task.isCancelled else { return }
        guard CGPreflightScreenCaptureAccess() else { recordingAccessLost(); return }
        if case ShotError.windowChanged = error {
          if stitch.count == 0 { close("窗口已变化，请在同一个窗口内重新选择") }
          else { interruptedFrame = true; pause("请回原窗口继续，或复制部分") }
        } else if stitch.count == 0 { close("无法开始长截图，请检查录屏权限和选区") }
        else { interruptedFrame = true; pause("采集已暂停，点继续重试") }
      }
    }
  }

  // The consumer owns the stream until its final frame is accounted for.
  // Only an explicit cancellation, permission loss or invalid target may
  // abandon a pending merge.
  func listen(to feed: ScrollFrames, selected: ScrollTarget? = nil, allowed: @escaping @MainActor () -> Bool,
              onStop: @escaping @MainActor () -> Void) {
    if stitch.count == 0, target == nil, let selected { target = selected }
    frames = feed
    lastProcessed = nil
    streamAccess = allowed
    task = Task {
      defer {
        onStop()
        if frames === feed { frames = nil; task = nil; streamAccess = nil }
      }
      do {
        for try await sample in feed.samples {
          try Task.checkCancellation()
          guard sample.checkedAtSource || allowed() else { recordingAccessLost(); return }
          guard sample.source == target, !requireOriginal || originalTargetVisible else {
            guard stitch.count > 0 else { close("窗口已变化，请重新选择长截图区域"); return }
            interruptedFrame = true
            pause("请回原窗口继续，或复制部分")
            return
          }
          var valid = true, accessLost = false
          do {
            let moved = try await collect(height: sample.image.height, update: {
              try await stitch.adding(sample.image)
            }) {
              // Matching can outlive authorization. Only retain frames
              // accepted both before decoding and at the merge point.
              if !allowed() { accessLost = true; return false }
              // The merge point needs a fresh hit test, but only one.
              let drives = self.automatic || self.validateTailTarget
              valid = self.requireOriginal
                ? self.originalTargetVisible && (!drives || self.canSendInput)
                : !drives || self.canDrive()
              return valid
            }
            if accessLost { recordingAccessLost(); return }
            if moved {
              lastMovement = sample.received
            } else if let start = drainStarted, valid, !partial,
              sample.received >= max(lastMovement ?? start, start) + Self.tailQuiet,
              feed.lastReceived == sample.received {
              // Check on every successful match. Sampling this condition
              // only when a timer fires can miss every quiet frame when a
              // caret repaints at the same cadence as the timer.
              await feed.finishIfLatest(sample)
              try Task.checkCancellation()
            }
          } catch StitchError.ambiguous { continue }
          guard valid else {
            interruptedFrame = true
            pause("目标窗口已变化，已暂停")
            return
          }
          lastProcessed = sample.received
          if automatic && !draining { drive(upward: self.upward) }
        }
        guard !Task.isCancelled else { return }
        guard allowed() else { recordingAccessLost(); return }
        guard !draining else { return }
        interruptedFrame = true
        pause("采集已中断，点继续重试")
      } catch {
        guard !Task.isCancelled else { return }
        // ScreenCaptureKit may close the stream without a final sample.
        if case ScrollFrames.Interruption.permission = error { recordingAccessLost(); return }
        guard allowed() else { recordingAccessLost(); return }
        if stitch.count == 0 { close("无法开始长截图，请检查选区"); return }
        if case ScrollFrames.Interruption.overflow = error {
          interruptedFrame = true
          pause("滚动过快，点继续后往回滚动")
        } else if case StitchError.limit = error { stopAtLimit() }
        else { interruptedFrame = true; pause("采集已中断，点继续重试") }
      }
    }
  }

  private func beginDraining() {
    // Stop generating events immediately. Frames already in flight still
    // belong to the original automatic target until the stream has ended.
    missedTail = false
    validateTailTarget = automatic
    stopDriver()
    drainStarted = .now
  }

  private func drainFrames() async {
    guard !Task.isCancelled, let start = drainStarted else { return }
    defer {
      if !Task.isCancelled { drainStarted = nil; validateTailTarget = false; missedTail = false }
    }
    if let frames, let task {
      // A single pulse can keep a web view moving for several hundred ms.
      // Use the producer's clock. A busy matcher may still be processing
      // the previous pulse and has no knowledge of the newest viewport yet.
      let deadline = start + .milliseconds(550)
      let quiet = Self.tailQuiet
      while !Task.isCancelled && self.frames === frames {
        let newest = frames.lastReceived
        let until = min(deadline, max(newest ?? start, start) + quiet)
        guard until > .now else { break }
        try? await Task.sleep(until: until, clock: .continuous)
      }
      guard !Task.isCancelled else { return }
      let cutoff = min(deadline, .now)
      frames.finishAfterPendingFrames()
      await task.value
      guard !Task.isCancelled else { return }
      // Include motion already queued at cutoff without hiding a known
      // interruption, such as loss of screen recording access.
      if !partial, let lastMovement, lastMovement + quiet > cutoff {
        interruptedFrame = true
        hint = "页面仍在滚动，点继续可续接"
      }
    } else {
      task?.cancel()
      task = nil
    }
    if restoring {
      restoring = false
      interruptedFrame = true
      hint = "尚未接上，点继续或复制部分"
    }
    paused = true
  }

  @discardableResult func pauseAfterPendingFrames() -> Task<Void, Never>? {
    guard model?.scrolling === self, !draining, !exporting, !paused else { return nil }
    beginDraining()
    hint = "正在收取末帧…"
    let work = Task {
      await drainFrames()
      guard !Task.isCancelled, model?.scrolling === self else { return }
      if reconnecting && !interruptedFrame { hint = "未接上，继续后往回滚动" }
      else if !partial { hint = "已暂停，点继续可续接" }
      completion = nil
    }
    completion = work
    return work
  }

  enum Destination { case copy(ShotClipboard), edit }

  @discardableResult
  func finish(_ destination: Destination, onCopied: (@MainActor (Model) async -> Void)? = nil) -> Task<Void, Never>? {
    guard !exporting, !draining, stitch.count > 0, model?.scrolling === self else { return nil }
    guard !restoring else {
      pause("尚未接上，点继续或复制部分")
      return nil
    }
    let acceptedPartial = partial
    let acceptedRevision = pauseRevision
    // Re-check an active stream once more after asynchronous encoding. A
    // second explicit request on a paused result needs no recording grant.
    let allowed = streamAccess
    beginDraining()
    exporting = true
    hidePreview()
    let export = Task {
      do {
        await drainFrames()
        try Task.checkCancellation()
        guard let model, model.scrolling === self else { return }
        // If the tail failed after a normal copy/edit click, the user has
        // never seen the partial-result label. Leave the clipboard untouched.
        guard !partial || (acceptedPartial && pauseRevision == acceptedRevision) else {
          // Keep the actual reason when the window changed or the page
          // is still moving. Scrolling back only helps a broken seam.
          let alignmentFailed = reconnecting && !interruptedFrame
          retryExport(limited ? stitch.limitHint : alignmentFailed ? "末段未接上，继续或复制部分" : hint)
          return
        }
        hint = "正在合成长图…"
        @MainActor func canDeliver() -> Bool {
          guard model.scrolling === self else { return false }
          if allowed?() == false {
            recordingAccessLost()
            retryExport(hint)
            return false
          }
          return true
        }
        switch destination {
        case .copy(let clipboard):
          let data = try await ScrollDelivery.png(stitch)
          try Task.checkCancellation()
          guard canDeliver() else { return }
          switch clipboard.commit(data) {
          case .copied:
            let message = partial ? "已复制截取部分（高 \(stitch.height) 像素）" : "已复制长截图"
            completion = nil
            close()
            if let onCopied { await onCopied(model) }
            else {
              model.shotResult.copied(message, png: data, model: model, isScroll: true)
              await model.shotFeedback.completed(.copied)
            }
          case .changed: retryExport("剪贴板已变化，请重新复制")
          case .failed: retryExport("复制失败，请重试或编辑保存")
          }
        case .edit:
          let image = try await stitch.finish()
          let preview = try await ScrollDocument.preview(image)
          try Task.checkCancellation()
          guard canDeliver() else { return }
          completion = nil
          close()
          model.edit(image, isScroll: true, scrollPreview: preview)
        }
      } catch is ScrollDelivery.Unreadable {
        if !Task.isCancelled { retryExport("系统无法读取，请编辑裁切或撤回一段") }
      } catch {
        if !Task.isCancelled { retryExport("合成失败，请回退后重试") }
      }
    }
    completion = export
    return export
  }

  private func retryExport(_ message: String) {
    completion = nil
    exporting = false
    updatePreview()
    hint = message
  }
  func close(_ message: String = "") {
    guard model?.scrolling === self else { return }
    escape.stop()
    outline?.close()
    outline = nil
    stopDriver()
    completion?.cancel()
    completion = nil
    exporting = false
    drainStarted = nil
    detached = false
    restoring = false
    requireOriginal = false
    task?.cancel()
    frames = nil
    streamAccess = nil
    reconnecting = false
    hidePreview()
    stitch = ScrollCanvas()
    task = nil
    NotificationCenter.default.removeObserver(self)
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    panel.makeFirstResponder(nil)
    panel.contentView = nil
    panel.close()
    model?.scrolling = nil
    model?.busy = false
    if !message.isEmpty { model?.shotNotice(message) }
  }
}

private struct LongControls: View {
  let session: LongCapture
  private var status: String {
    if session.draining { return "正在收取末帧…" }
    if session.exporting { return "正在合成…" }
    return session.hint
  }

  var body: some View { panelContent.panelHintLayer() }

  @ViewBuilder private var panelContent: some View {
    HStack(spacing: 6) {
      Image(systemName: session.reconnecting ? "arrow.uturn.up" :
        session.paused ? "pause.fill" : session.automatic ? (session.upward ? "chevron.up.2" : "chevron.down.2") : "arrow.up.arrow.down")
        .font(.system(size: 14, weight: .bold)).foregroundStyle(Color.studioAccent)
        .frame(width: 26, height: 32)
        .background(Color.studioAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
        .overlay {
          RoundedRectangle(cornerRadius: 7).strokeBorder(Color.studioAccent.opacity(0.28))
          VStack(spacing: 2) {
            ForEach(0..<3) { i in
              Capsule().fill(Color.studioAccent.opacity(0.8)).frame(width: i == 1 ? 5 : 3, height: 1)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 1) {
        Text(status).foregroundStyle(session.partial ? Color.studioAccent : Color.primary)
          .font(.system(size: 12, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        if session.stitch.count > 0 {
          Text(session.partial ? "已截 \(session.stitch.height) px" : "\(session.stitch.height) px").font(.system(size: 11))
            .monospacedDigit().foregroundStyle(.secondary)
        }
      }.frame(maxWidth: .infinity, alignment: .leading).help(session.hint)
      HStack(spacing: 6) {
        HStack(spacing: 2) {
          ForEach([true, false], id: \.self) { up in
            let running = session.automatic && session.upward == up
            let title = up ? "自动向上滚动" : "自动向下滚动"
            PanelIcon(title: running ? "转为手动滚动" : title,
              symbol: running ? "hand.raised.fill" : (up ? "arrow.up.circle" : "arrow.down.circle")) {
              session.resume(auto: !running, upward: up)
            }
          }
        }.disabled(session.stitch.count == 0 || session.limited || session.reconnecting || session.restoring)
        PanelIcon(title: "撤回上一段", symbol: "arrow.uturn.backward") { session.undo() }
          .disabled(!session.stitch.canUndo)
        PanelIcon(title: session.paused ? "继续" : "暂停",
          symbol: session.paused ? "play.fill" : "pause.fill") {
          if session.paused { session.resume() } else { session.pauseAfterPendingFrames() }
        }
        .disabled(session.limited || session.stitch.count == 0)
        Divider().frame(height: 18)
        PanelIcon(title: session.partial ? "编辑已截部分" : "编辑长截图", symbol: "pencil") { session.finish(.edit) }
          .disabled(session.stitch.count == 0 || session.restoring)
        Button(session.partial ? "复制部分" : "复制", systemImage: "doc.on.doc") {
          session.finish(.copy(ShotClipboard(.general)))
        }
          .buttonStyle(ScrollKey(primary: true))
          .panelHint(session.partial ? "仅复制已经接上的部分" : "复制长截图 ⌘C")
          .keyboardShortcut("c", modifiers: .command)
          .disabled(session.stitch.count == 0 || session.restoring)
      }.fixedSize().disabled(session.exporting || session.draining)
      PanelIcon(title: "取消长截图 Esc", symbol: "xmark") { session.close() }.keyboardShortcut(.cancelAction)
    }.buttonStyle(ScrollKey()).labelStyle(.titleAndIcon).padding(.horizontal, 10)
      .frame(width: 500, height: 56).menuBarGlass()
  }
}

private struct ScrollKey: ButtonStyle {
  var primary = false
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    let cap = RoundedRectangle(cornerRadius: 10, style: .continuous)
    configuration.label.font(.system(size: 12, weight: .semibold)).lineLimit(1)
      .padding(.horizontal, 10).frame(height: 30)
      .foregroundStyle(primary ? Color.white : Color.primary)
      .background(primary ? Color.studioAction : Color.primary.opacity(0.07), in: cap)
      .overlay(cap.strokeBorder(.primary.opacity(0.10), lineWidth: 0.5))
      .contentShape(cap).opacity(!enabled ? 0.4 : configuration.isPressed ? 0.65 : 1)
  }
}
