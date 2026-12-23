import ScreenCaptureKit
import SwiftUI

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
  private let escape = SelectionEscape()
  private let panel: Popup
  var quiet: Bool { model?.reduced == true }
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var frames: ScrollFrames?
  @ObservationIgnored private var completion: Task<Void, Never>?
  @ObservationIgnored private var movement = 0
  @ObservationIgnored private var lastMovement: ContinuousClock.Instant?
  @ObservationIgnored private var lastStationary: ContinuousClock.Instant?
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
  @ObservationIgnored private var validateTailTarget = false
  var partial: Bool { limited || reconnecting || interruptedFrame }
  private(set) var draining = false
  private(set) var paused = false
  private(set) var exporting = false
  private(set) var hint = "正在获取首帧…"
  init(model: Model, screen: NSScreen) {
    self.model = model
    self.screen = screen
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
      self, selector: #selector(interrupted),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    for name in [
      NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
      NSWorkspace.activeSpaceDidChangeNotification,
    ] {
      NSWorkspace.shared.notificationCenter.addObserver(
        self, selector: #selector(interrupted), name: name, object: nil)
    }
  }
  @objc private func interrupted() { close("屏幕或桌面发生变化，已停止长截图") }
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
    guard !selection.isEmpty, stitch.last != nil, !exporting else { return }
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
    let updated: ScrollCanvas
    do {
      updated = try await stitch.adding(image)
    } catch StitchError.ambiguous {
      try Task.checkCancellation()
      guard valid() else { return false }
      reconnecting = true
      stopDriver()
      hint = Self.alignmentHint
      throw StitchError.ambiguous
    }
    try Task.checkCancellation()
    guard valid() else { return false }
    if reconnecting || interruptedFrame {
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
      (preview?.contentView as? ScrollPreview)?.mark(position: stitch.position, rows: image.height, total: stitch.height)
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
    model?.wheel.setLongCaptureBypass(false)
  }

  func pause(_ reason: String) {
    stopDriver()
    task?.cancel()
    task = nil
    frames = nil
    paused = true
    hint = reason
  }

  func undo() {
    guard !draining, !exporting, stitch.canUndo else { return }
    limited = false
    pause("已撤回，点继续可续接")
    reconnecting = false
    interruptedFrame = false
    stitch.undo()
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
    return ScrollTarget.at(center, ignoring: overlays)
  }

  private func canDrive() -> Bool {
    guard let target, let foreground, CGPreflightPostEventAccess(),
      NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground else { return false }
    return windowAtCenter() == target
  }

  private func drive(upward: Bool) {
    guard automatic, driverTask == nil, frames != nil, stitch.count > 0 else { return }
    driverTask = Task { @MainActor in
      var driver = ScrollDriver()
      var previous = movement
      while !Task.isCancelled, automatic {
        guard !reconnecting, canDrive(), let target, CGPreflightScreenCaptureAccess() else {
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
        do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
      }
    }
  }

  func resume(auto: Bool = false, upward: Bool = false) {
    guard !limited, !exporting, !draining, model?.scrolling === self else { return }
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
    hint = stitch.count == 0 ? "正在获取首帧…" : reconnecting ? Self.alignmentHint : "上下滚动，截好后点复制"
    // Switching direction or returning to the wheel must not tear down the
    // screen stream. Intermediate frames are needed for overlapping seams.
    if frames != nil {
      if auto { drive(upward: upward) }
      return
    }
    task?.cancel()
    task = Task {
      do {
        var content = try await SCShareableContent.excludingDesktopWindows(
          false, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        // On a cold launch the toolbar may already be visible to AppKit
        // before ScreenCaptureKit lists its owner. Never capture without
        // excluding our own process, even while waiting for registration.
        for delay in [45, 120] where !content.applications.contains(where: { $0.processID == getpid() }) {
          try await Task.sleep(for: .milliseconds(delay))
          guard CGPreflightScreenCaptureAccess() else { throw StitchError.render }
          content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
          try Task.checkCancellation()
        }
        guard let id = screen.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID,
          let display = content.displays.first(where: { $0.displayID == id }),
          let own = content.applications.first(where: { $0.processID == getpid() })
        else { throw StitchError.render }
        let filter = SCContentFilter(
          display: display, excludingApplications: [own], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = region
        config.width = Int(region.width * screen.backingScaleFactor)
        config.height = Int(region.height * screen.backingScaleFactor)
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        if stitch.count == 0 { target = windowAtCenter() }
        let feed = ScrollFrames(width: config.width, height: config.height)
        let stream = try await feed.start(filter: filter, configuration: config)
        guard !Task.isCancelled, model?.scrolling === self else { feed.stop(stream); return }
        listen(to: feed, allowed: { CGPreflightScreenCaptureAccess() },
               onStop: { feed.stop(stream) })
      } catch {
        guard !Task.isCancelled else { return }
        if stitch.count == 0 { close("无法开始长截图，请检查录屏权限和选区") }
        else { interruptedFrame = true; pause("采集已暂停，点继续重试") }
      }
    }
  }

  // The consumer owns the stream until its final frame is accounted for.
  // Only an explicit cancellation, permission loss or invalid target may
  // abandon a pending merge.
  func listen(to feed: ScrollFrames, allowed: @escaping @MainActor () -> Bool,
              onStop: @escaping @MainActor () -> Void) {
    frames = feed
    task = Task {
      defer {
        onStop()
        if frames === feed { frames = nil; task = nil }
      }
      do {
        for try await sample in feed.samples {
          try Task.checkCancellation()
          guard allowed() else { close("录屏权限已关闭"); return }
          var valid = true
          do {
            let moved = try await collect(sample.image) {
              valid = !(self.automatic || self.validateTailTarget) || self.canDrive()
              return valid
            }
            if moved { lastMovement = sample.received }
            else if draining && valid { lastStationary = sample.received }
          } catch StitchError.ambiguous { continue }
          guard valid else {
            interruptedFrame = true
            pause("目标窗口已变化，已暂停")
            return
          }
          if automatic && !draining { drive(upward: self.upward) }
        }
        guard !Task.isCancelled, !draining else { return }
        interruptedFrame = true
        pause("采集已中断，点继续重试")
      } catch {
        guard !Task.isCancelled else { return }
        if stitch.count == 0 { close("无法开始长截图，请检查选区"); return }
        if case StitchError.limit = error { stopAtLimit() }
        else { interruptedFrame = true; pause("采集已中断，点继续重试") }
      }
    }
  }

  private func beginDraining() {
    // Stop generating events immediately. Frames already in flight still
    // belong to the original automatic target until the stream has ended.
    validateTailTarget = automatic
    stopDriver()
    draining = true
  }

  private func drainFrames() async {
    defer { draining = false; validateTailTarget = false }
    if let frames, let task {
      // A single pulse can keep a web view moving for several hundred ms.
      // Use the producer's clock. A busy matcher may still be processing
      // the previous pulse and has no knowledge of the newest viewport yet.
      let start = ContinuousClock.now
      let deadline = start + .milliseconds(550)
      let quiet = Duration.milliseconds(90)
      while !Task.isCancelled && self.frames === frames {
        let newest = frames.lastReceived
        // A blinking caret or spinner can keep the producer busy even at
        // rest. Only the newest, fully matched frame can prove stillness.
        // Never cut ahead of a queued frame or an unresolved seam.
        if let newest, newest == lastStationary, !partial,
          newest >= max(lastMovement ?? start, start) + quiet { break }
        let until = min(deadline, max(newest ?? start, start) + quiet)
        guard until > .now else { break }
        try? await Task.sleep(until: until, clock: .continuous)
      }
      guard !Task.isCancelled else { return }
      let cutoff = min(deadline, .now)
      frames.finishAfterPendingFrames()
      await task.value
      // Include motion that was already on the producer queue at cutoff.
      if let lastMovement, lastMovement + quiet > cutoff {
        interruptedFrame = true
        hint = "页面仍在滚动，点继续可续接"
      }
    } else {
      task?.cancel()
      task = nil
    }
    paused = true
  }

  @discardableResult func pauseAfterPendingFrames() -> Task<Void, Never>? {
    guard !draining, !exporting, !paused else { return nil }
    beginDraining()
    hint = "正在收取末帧…"
    let work = Task {
      await drainFrames()
      guard !Task.isCancelled, model?.scrolling === self else { return }
      if reconnecting { hint = "未接上，继续后往回滚动" }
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
    let acceptedPartial = partial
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
        guard acceptedPartial || !partial else {
          // Keep the actual reason when the window changed or the page
          // is still moving. Scrolling back only helps a broken seam.
          retryExport(limited ? stitch.limitHint : reconnecting ? "末段未接上，继续或复制部分" : hint)
          return
        }
        hint = "正在合成长图…"
        switch destination {
        case .copy(let clipboard):
          let data = try await stitch.png()
          try Task.checkCancellation()
          guard model.scrolling === self else { return }
          switch clipboard.commit(data) {
          case .copied:
            let message = partial ? "已复制已截部分 · \(stitch.height) px" : "已复制长截图"
            completion = nil
            close()
            if let onCopied { await onCopied(model) }
            else {
              model.shotResult.copied(message, png: data, model: model)
              await model.shotFeedback.completed(.copied)
            }
          case .changed: retryExport("剪贴板已变化，请重新复制")
          case .failed: retryExport("复制失败，请重试或编辑保存")
          }
        case .edit:
          let image = try await stitch.finish()
          try Task.checkCancellation()
          guard model.scrolling === self else { return }
          completion = nil
          close()
          model.edit(image)
        }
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
    task?.cancel()
    frames = nil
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
        }.disabled(session.stitch.count == 0 || session.limited || session.reconnecting)
        PanelIcon(title: "撤回上一段", symbol: "arrow.uturn.backward") { session.undo() }
          .disabled(!session.stitch.canUndo)
        PanelIcon(title: session.paused ? "继续" : "暂停",
          symbol: session.paused ? "play.fill" : "pause.fill") {
          if session.paused { session.resume() } else { session.pauseAfterPendingFrames() }
        }
        .disabled(session.limited || session.stitch.count == 0)
        Divider().frame(height: 18)
        PanelIcon(title: session.partial ? "编辑已截部分" : "编辑长截图", symbol: "pencil") { session.finish(.edit) }
          .disabled(session.stitch.count == 0)
        Button(session.partial ? "复制部分" : "复制", systemImage: "doc.on.doc") {
          session.finish(.copy(ShotClipboard(.general)))
        }
          .buttonStyle(ScrollKey(primary: true))
          .panelHint(session.partial ? "仅复制已经接上的部分" : "复制长截图 ⌘C")
          .keyboardShortcut("c", modifiers: .command)
          .disabled(session.stitch.count == 0)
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
      .background((primary ? Color.studioAction : Color.primary.opacity(0.07)).gradient, in: cap)
      .overlay(cap.strokeBorder(.primary.opacity(0.10), lineWidth: 0.5))
      .contentShape(cap).opacity(!enabled ? 0.4 : configuration.isPressed ? 0.65 : 1)
  }
}
