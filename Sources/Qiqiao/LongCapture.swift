import ScreenCaptureKit
import SwiftUI

extension Model {
  func longCapture(keepWorkspace: Bool = false) {
    guard !busy, editing == nil,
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
  private var task: Task<Void, Never>?
  @ObservationIgnored private var previewTask: Task<Void, Never>?
  private var preview: NSPanel?
  private var selection = CGRect.zero
  private var target: ScrollTarget?
  private var center = CGPoint.zero
  private(set) var automatic = false
  private var region = CGRect.zero
  private(set) var stitch = Stitch()
  private(set) var candidate: CGImage?
  private var toolbarFrame: CGRect?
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
    panel.dismissAction = { [weak self] in self?.dismiss() }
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
    guard !selection.isEmpty, toolbarFrame == nil, stitch.last != nil else { return }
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
          if snapshot.last !== stitch.last { updatePreview() }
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
      if !window.isVisible { window.order(.below, relativeTo: panel.windowNumber) }
    }
  }

  private static let alignmentHint = "画面难以对齐，已保留前段。\n回到预览位置后小幅滚动。"

  private func dismiss() {
    if toolbarFrame != nil { returnToControls() } else { close() }
  }
  func review() {
    guard let candidate, let previous = stitch.last, !exporting, toolbarFrame == nil else {
      return
    }
    if !paused { pause("已暂停，点继续可自动寻找接缝") }
    hidePreview()
    toolbarFrame = panel.frame
    let visible = screen.visibleFrame
    let frame = CGRect(x: visible.midX - 300, y: visible.midY - 210, width: 600, height: 420)
    panel.contentView = NSHostingView(
      rootView: SeamReview(session: self, previous: previous, next: candidate))
    panel.setFrame(frame, display: true)
    panel.makeKeyAndOrderFront(nil)
  }
  func returnToControls() {
    guard let frame = toolbarFrame else { return }
    toolbarFrame = nil
    panel.contentView = NSHostingView(rootView: LongControls(session: self))
    panel.setFrame(frame, display: true)
    updatePreview()
  }
  func accept(_ image: CGImage, delta: Int) {
    guard paused, !exporting, candidate === image, model?.scrolling === self else { return }
    do {
      try stitch.appendManual(image, delta: delta)
      hint = "已拼接，点继续后再向下滚动"
    } catch StitchError.limit {
      hint = "已到容量上限，请完成或回退"
    } catch {
      hint = "未能拼接，已保留前段"
    }
    candidate = nil
    returnToControls()
  }
  func collect(_ image: CGImage, compactAfter: Int? = nil, valid: () -> Bool) async throws -> Bool {
    do {
      let updated = try await stitch.adding(image, compactAfter: compactAfter)
      try Task.checkCancellation()
      guard valid() else { return false }
      if updated.height != stitch.height {
        stitch = updated
        updatePreview()
        hint = "向下滚动，截到需要的位置后点完成"
        return true
      }
      return false
    } catch StitchError.ambiguous {
      try Task.checkCancellation()
      guard let last = stitch.last, image.width == last.width, image.height == last.height else {
        throw StitchError.changedSize
      }
      guard valid() else { return false }
      try stitch.validateManual(image, delta: 1)
      candidate = image
      throw StitchError.ambiguous
    }
  }

  #if PREVIEW_FIXTURES
    @ObservationIgnored fileprivate var observedDelta: Int?
    static func verifySeamPanel() async throws {
      let model = Model()
      guard let screen = NSScreen.main else { throw StitchError.render }
      let session = LongCapture(model: model, screen: screen)
      model.scrolling = session
      defer { session.close() }
      let panel = session.panel
      panel.alphaValue = 0
      panel.ignoresMouseEvents = true
      let original = CGRect(
        x: screen.frame.midX - 250, y: screen.frame.midY, width: 500, height: 56)
      panel.contentView = try session.alignmentPreview(review: false)
      panel.setFrame(original, display: false)
      func press(_ characters: String, code: UInt16, flags: NSEvent.ModifierFlags = [],
                 repeating: Bool = false, handled: Bool = true) async throws {
        try await Task.sleep(for: .milliseconds(200))
        guard
          let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: repeating, keyCode: code),
          panel.performKeyEquivalent(with: event) || !handled
        else { throw StitchError.render }
        try await Task.sleep(for: .milliseconds(120))
      }
      session.review()
      try await press("\u{1b}", code: 53)
      guard session.candidate != nil, session.stitch.count == 1, panel.frame == original else {
        throw StitchError.ambiguous
      }
      session.review()
      try await press("\u{f703}", code: 124)
      try await press("\r", code: 36)
      guard session.stitch.height == 501, session.candidate == nil, panel.frame == original,
        session.paused, session.stitch.count == 2
      else { throw StitchError.changedSize }
      session.undo()
      guard session.stitch.height == 400 else { throw StitchError.limit }
      print("seam sandbox=1 esc=retained right=101 return=applied toolbar=restored undo=400")

      session.stitch = Stitch()
      panel.contentView = try session.alignmentPreview(review: false, repeating: true)
      guard let pending = session.candidate,
        try await session.stitch.manualDistances(pending) == [30, 110, 190]
      else { throw StitchError.ambiguous }
      session.review()
      try await press("\u{f703}", code: 124, flags: [.option, .function])
      guard session.observedDelta == 110 else { throw StitchError.changedSize }
      try await press("\u{f703}", code: 124, flags: .option, repeating: true)
      guard session.observedDelta == 190 else { throw StitchError.changedSize }
      try await press("\u{f703}", code: 124, flags: .option, handled: false)
      guard session.observedDelta == 190, session.candidate === pending else { throw StitchError.render }
      print("seam function=110 repeat=190 boundary=190 candidate=retained")
      try await press("\u{f702}", code: 123, flags: .option)
      try await press("\u{f703}", code: 124)
      guard session.candidate === pending, session.stitch.count == 1 else { throw StitchError.render }
      try await press("\r", code: 36)
      guard session.stitch.height == 511, session.candidate == nil, panel.frame == original,
        session.paused, session.stitch.count == 2
      else { throw StitchError.changedSize }
      session.undo()
      guard session.stitch.height == 400 else { throw StitchError.limit }
      print("seam alternatives=30,110,190 preview=retained applied=111 undo=400")
    }
    func alignmentPreview(review: Bool, repeating: Bool = false) throws -> NSView {
      let sample = ImageRenderer(
        content: VStack(alignment: .leading, spacing: 12) {
          Text("行程安排").font(.largeTitle.bold())
          ForEach(["抵达车站", "沿湖漫步", "参观展览"], id: \.self) { title in
            Label(title, systemImage: "circle").font(.title2)
          }
        }.padding(18).frame(width: 260, height: 250).foregroundStyle(Color.ink).background(Color.studioPanel))
      sample.scale = 2
      let rows = ImageRenderer(
        content: VStack(spacing: 0) {
          ForEach(0..<6, id: \.self) { _ in
            Label("待办事项", systemImage: "circle").font(.title2)
              .frame(width: 260, height: 40)
              .overlay(alignment: .bottom) { Rectangle().frame(height: 1) }
          }
        }.foregroundStyle(Color.ink).background(Color.studioPanel))
      rows.scale = 2
      guard let image = repeating ? rows.cgImage : sample.cgImage else { throw StitchError.render }
      guard let first = image.cropping(to: CGRect(x: 0, y: 0, width: 520, height: 400)),
        let second = image.cropping(to: CGRect(x: 0, y: repeating ? 30 : 100, width: 520, height: 400))
      else { throw StitchError.render }
      _ = try stitch.append(first)
      candidate = second
      pause(Self.alignmentHint)
      if review {
        return NSHostingView(rootView: SeamReview(session: self, previous: first, next: second))
      }
      return NSHostingView(rootView: LongControls(session: self))
    }
  #endif
  func pause(_ reason: String) {
    task?.cancel()
    automatic = false
    paused = true
    hint = reason
  }
  func undo() {
    pause("往回滚到预览位置，再继续")
    candidate = nil
    stitch.undo()
    updatePreview()
  }
  func resume(auto: Bool = false) {
    if auto {
      guard target != nil else {
        pause("选区中心需对准窗口，请手动滚动")
        return
      }
      guard CGPreflightPostEventAccess() || CGRequestPostEventAccess() else {
        pause("自动滚动需辅助功能权限，可手动继续")
        return
      }
      guard model?.scrolling === self else { return }
    }
    candidate = nil
    automatic = auto
    task?.cancel()
    paused = false
    hint = stitch.count == 0 ? "正在获取首帧…" : "向下滚动，截到需要的位置后点完成"
    task = Task {
      do {
        let content = try await SCShareableContent.excludingDesktopWindows(
          false, onScreenWindowsOnly: true)
        try Task.checkCancellation()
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
        var driver = ScrollDriver()
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if stitch.count == 0 { target = ScrollTarget.at(center) }
        @MainActor func valid() -> Bool {
          target != nil && NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground
            && CGPreflightPostEventAccess() && ScrollTarget.at(center) == target
        }
        if !auto {
          let frames = ScrollFrames(width: config.width, height: config.height)
          let stream = try await frames.start(filter: filter, configuration: config)
          defer { frames.stop(stream) }
          try Task.checkCancellation()
          let baseline = stitch.count
          for try await image in frames.images {
            try Task.checkCancellation()
            guard CGPreflightScreenCaptureAccess() else {
              close("录屏权限已关闭")
              return
            }
            do {
              _ = try await collect(image, compactAfter: baseline) { true }
              if candidate != nil {
                candidate = nil
                hint = "已接上，继续向下滚动"
              }
            } catch StitchError.ambiguous {
              // Keep the last verified frame as the reference. A transient repaint
              // or a small scroll back can reconnect without stopping the session.
              let above = try await stitch.isAboveEnd(image)
              try Task.checkCancellation()
              hint = above ? "这段已截取，向下滚动可继续" : "滚回预览末尾，接上后会自动继续"
            }
          }
          return
        }
        while !Task.isCancelled {
          if !valid() {
            pause("目标窗口已变化，已停止自动滚动")
            return
          }
          guard CGPreflightScreenCaptureAccess() else {
            close("录屏权限已关闭")
            return
          }
          let image = try await SCScreenshotManager.captureImage(
            contentFilter: filter, configuration: config)
          try Task.checkCancellation()
          let moved = try await collect(image) { valid() }
          if !valid() {
            pause("目标窗口已变化，已停止自动滚动")
            return
          }
          switch driver.next(moved: moved) {
          case .advance:
            guard let target, CGPreflightScreenCaptureAccess(),
              let event = ScrollDriver.event(center: center, height: region.height)
            else {
              pause("无法滚动，可手动继续")
              return
            }
            event.postToPid(target.pid)
            hint = "正在自动向下滚动"
          case .wait: hint = "等待页面更新…"
          case .stop:
            pause("页面未移动，可完成或手动继续")
            return
          }
          try await Task.sleep(for: .milliseconds(540))
        }
      } catch {
        guard !Task.isCancelled else { return }
        if stitch.count == 0 {
          close("无法开始长截图，请检查录屏权限和选区")
          return
        }
        switch error as? StitchError {
        case .ambiguous: pause(Self.alignmentHint)
        case .limit: pause("已到容量上限，请完成或回退")
        default: pause("采集暂停，可重试或完成已有部分")
        }
      }
    }
  }
  func finish() {
    candidate = nil
    pause("正在合成长图…")
    exporting = true
    hidePreview()
    task = Task {
      do {
        let image = try await stitch.finish()
        try Task.checkCancellation()
        close()
        model?.edit(image)
      } catch {
        if !Task.isCancelled {
          exporting = false
          updatePreview()
          hint = "合成失败，请回退后重试"
        }
      }
    }
  }
  func close(_ message: String = "") {
    guard model?.scrolling === self else { return }
    escape.stop()
    task?.cancel()
    candidate = nil
    toolbarFrame = nil
    hidePreview()
    stitch = Stitch()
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

private struct SeamReview: View {
  let session: LongCapture
  let previous: CGImage
  let next: CGImage
  @State private var delta: Int
  @State private var distances: [Int] = []
  @State private var crowded = false
  init(session: LongCapture, previous: CGImage, next: CGImage) {
    self.session = session
    self.previous = previous
    self.next = next
    _delta = State(initialValue: max(1, previous.height / 4))
  }
  var body: some View { panelContent.panelHintLayer() }

  @ViewBuilder private var panelContent: some View {
    ManualSeamView(
      previous: previous, next: next,
      preview: try? session.stitch.seamPreview(next, delta: delta),
      delta: $delta, distances: distances, crowded: crowded,
      onApply: { session.accept(next, delta: delta) },
      onCancel: { session.returnToControls() }
    )

    .environment(\.clayQuiet, session.quiet)
    #if PREVIEW_FIXTURES
    .onChange(of: delta) { _, value in
      session.observedDelta = value
      print("seam preview", value, "alternatives", distances)
    }
    #endif
    .task {
      // Suggestions never move the seam, including if the user started adjusting it.
      do {
        let options = try await session.stitch.manualDistances(next)
        guard !Task.isCancelled, session.candidate === next else { return }
        distances = options
      } catch StitchError.ambiguous {
        guard !Task.isCancelled, session.candidate === next else { return }
        crowded = true
      } catch { return }
    }
  }
}

private struct LongControls: View {
  let session: LongCapture
  private var status: String {
    if session.exporting { return "正在合成…" }
    if session.paused || session.candidate != nil || session.stitch.count == 0 {
      return session.hint
    }
    return session.automatic ? "自动滚动中" : "向下滚动截长图"
  }

  var body: some View { panelContent.panelHintLayer() }

  @ViewBuilder private var panelContent: some View {
    HStack(spacing: 6) {
      Image(systemName: session.candidate != nil ? "arrow.uturn.up" :
        session.paused ? "pause.fill" : session.automatic ? "chevron.down.2" : "arrow.down")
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
        Text(status).font(.system(size: 12, weight: .semibold)).lineLimit(2)
        if session.stitch.count > 0 {
          Text("\(session.stitch.height) px").font(.system(size: 11))
            .monospacedDigit().foregroundStyle(.secondary)
        }
      }.frame(maxWidth: .infinity, alignment: .leading).help(session.hint)
      HStack(spacing: 6) {
        if session.candidate != nil {
          Button("调接缝", systemImage: "rectangle.split.1x2") { session.review() }
        } else {
          Button(session.automatic ? "转手动" : "自动滚动",
            systemImage: session.automatic ? "hand.raised" : "play.circle.fill") {
            session.resume(auto: !session.automatic)
          }
            .panelHint(session.automatic ? "改用鼠标手动滚动" : "自动向下滚动并拼接")
            .disabled(session.stitch.count == 0)
        }
        PanelIcon(title: "撤回上一段", symbol: "arrow.uturn.backward") { session.undo() }
          .disabled(session.stitch.count < 2)
        PanelIcon(title: session.paused ? "继续" : "暂停",
          symbol: session.paused ? "play.fill" : "pause.fill") {
          if session.paused { session.resume() } else { session.pause("已暂停采集") }
        }
        Divider().frame(height: 18)
        Button("完成", systemImage: "checkmark") { session.finish() }.buttonStyle(ScrollKey(primary: true)).panelHint("完成长截图")
          .disabled(session.stitch.count == 0)
      }.fixedSize().disabled(session.exporting)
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
