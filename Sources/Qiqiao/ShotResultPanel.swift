import SwiftUI

// The captured text and codes belong to this panel, independent of any shelf recognition.
@MainActor final class ShotResultPanel {
  private(set) var window: Popup?
  private var heldForCapture = false
  private var reader: ReadingSession?
  private var timer: Task<Void, Never>?
  private var shelve: (() -> Void)?

  // Keep the actual toast in the compositor until the selection has its pixels.
  // Protected notices and recognition results must never be held for a shot.
  func prepareForCapture() {
    guard let window, window.isVisible, window.sharingType == .readOnly, reader == nil else {
      close()
      return
    }
    heldForCapture = true
    timer?.cancel()
    timer = nil
  }

  func finishCapture() {
    if heldForCapture { close() }
  }

  func close() {
    heldForCapture = false
    shelve = nil
    timer?.cancel()
    timer = nil
    reader?.close()
    reader = nil
    window?.orderOut(nil)
    window?.contentView = nil
    window = nil
  }

  private func makeWindow(width: CGFloat, height: CGFloat) -> Popup {
    let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    let bounds = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 800, height: 600)
    let size = CGSize(width: min(width, bounds.width), height: min(height, bounds.height))
    let panel = Popup(contentRect: CGRect(origin: .zero, size: size),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hidesOnDeactivate = false
    panel.sharingType = .none
    panel.level = .floating
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    panel.setFrameOrigin(CGPoint(x: bounds.midX - size.width / 2, y: bounds.maxY - size.height - 32))
    panel.dismissAction = { [weak self] in self?.close() }
    window = panel
    return panel
  }

  // An actionable receipt should wait for the pointer. A previous toast's
  // exit event must never close a newer result or restart a held countdown.
  func track(_ panel: Popup, hovering: Bool, lifetime: Duration) {
    guard window === panel, !heldForCapture else { return }
    timer?.cancel()
    timer = nil
    guard !hovering else { return }
    timer = Task { [weak self, weak panel] in
      do { try await Task.sleep(for: lifetime) } catch { return }
      guard let self, let panel, !Task.isCancelled, window === panel, !heldForCapture else { return }
      close()
    }
  }

  func updateNotice(_ version: String, review: @escaping @MainActor () -> Void) {
    guard window == nil else { return }
    let panel = makeWindow(width: 368, height: 62)
    panel.contentView = NSHostingView(rootView: HStack(spacing: 12) {
      Image(systemName: "arrow.down.circle.fill").font(.title2).foregroundStyle(Color.studioAccent)
      Text("七巧 \(version) 可用").font(.headline).lineLimit(1)
      Spacer(minLength: 4)
      Button("查看更新") { [weak self, weak panel] in
        guard let self, let panel, window === panel else { return }
        close()
        review()
      }.buttonStyle(ClayButton(primary: true))
      Button("稍后") { [weak self, weak panel] in
        if let panel, self?.window === panel { self?.close() }
      }.buttonStyle(.plain)
    }.padding(.horizontal, 16).frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
      .onHover { [weak self, weak panel] inside in
        if let panel { self?.track(panel, hovering: inside, lifetime: .seconds(9)) }
      })
    track(panel, hovering: false, lifetime: .seconds(9))
    panel.orderFrontRegardless()
  }

  // Keep the exact exported pixels for the lifetime of the action. A subsequent
  // copy in another app must neither replace this image nor be overwritten.
  func copied(_ text: String, png: Data, model: Model, isScroll: Bool = false) {
    close()
    let panel = makeWindow(width: 350, height: 52)
    let target = model.deck.selected
    let revision = model.shelfSelectionRevision
    shelve = { [weak model, weak self] in
      guard let model, let self else { return }
      close()
      guard model.deck.selected == target, model.shelfSelectionRevision == revision else {
        notice("暂存架已切换，未加入截图")
        return
      }
      model.shelveScreenshot(png, isScroll: isScroll) { [weak self] message in
        guard let self, self.window == nil else { return }
        self.notice(message)
      }
    }
    panel.contentView = NSHostingView(rootView: HStack(spacing: 10) {
      Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
      Text(text).lineLimit(1)
      Spacer(minLength: 4)
      Button("加入暂存架") { [weak self, weak panel] in
        guard let self, let panel, self.window === panel else { return }
        self.shelveCopiedShot()
      }.buttonStyle(ClayButton(primary: true))
        .help("将这张截图作为临时 PNG 放到当前暂存架，退出前请导出")
      Button { [weak self, weak panel] in
        if let panel, self?.window === panel { self?.close() }
      } label: { Image(systemName: "xmark").frame(width: 22, height: 22) }
        .buttonStyle(.plain).accessibilityLabel("关闭")
    }.padding(.horizontal, 12).frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
      .onHover { [weak self, weak panel] inside in
        if let panel { self?.track(panel, hovering: inside, lifetime: .seconds(4)) }
      })
    track(panel, hovering: false, lifetime: .seconds(4))
    panel.orderFrontRegardless()
  }

  func shelveCopiedShot() { shelve?() }

  func notice(_ text: String, shareable: Bool = false, reselect: (() -> Void)? = nil) {
    close()
    let panel = makeWindow(width: 410, height: 54)
    if shareable && reselect == nil { panel.sharingType = .readOnly }
    panel.ignoresMouseEvents = reselect == nil
    let lifetime: Duration = reselect == nil ? .seconds(2) : .seconds(9)
    panel.contentView = NSHostingView(rootView: HStack(spacing: 10) {
      Text(verbatim: text).foregroundStyle(Color.ink).lineLimit(2)
      if let reselect {
        Spacer(minLength: 0)
        Button("重新框选") { [weak self, weak panel] in
          guard let self, let panel, window === panel else { return }
          close()
          reselect()
        }.buttonStyle(ClayButton(primary: true)).fixedSize()
        Button { [weak self, weak panel] in
          if let panel, self?.window === panel { self?.close() }
        } label: {
          Image(systemName: "xmark").frame(width: 22, height: 22)
        }.buttonStyle(.plain).accessibilityLabel("关闭")
      }
    }.padding(.horizontal, 12).frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.cream, in: RoundedRectangle(cornerRadius: 14))
      .onHover { [weak self, weak panel] inside in
        if let panel, reselect != nil { self?.track(panel, hovering: inside, lifetime: lifetime) }
      })
    track(panel, hovering: false, lifetime: lifetime)
    panel.orderFrontRegardless()
  }
  func sampled(_ color: EditorColor, original: Int, board: NSPasteboard) {
    let issue: String?
    if board.changeCount != original { issue = "剪贴板已有新内容，未覆盖" }
    else if Clip.writePlain(color.text(.hex), to: board) == nil { issue = "已取色，未能复制" }
    else { issue = nil }
    offer(.color(color, issue), board: board)
  }

  // The uncommitted result lives only in this non-shareable window. Never
  // draw OCR text or put it on the clipboard without a new explicit click.
  private func offer(_ result: CopyOffer, board: NSPasteboard) {
    close()
    let panel = makeWindow(width: result.width, height: result.height)
    let lifetime: Duration = result.issue == nil ? .seconds(5) : .seconds(12)
    panel.contentView = NSHostingView(rootView: CopyOfferView(result: result,
      copy: { [weak self, weak panel] format in
        guard let self, let panel, window === panel else { return }
        if Clip.writePlain(result.value(format), to: board) != nil {
          notice(format.map { "已复制 " + result.value($0) } ?? "已复制识别文字")
        } else {
          offer(result.failed, board: board)
        }
      }, close: { [weak self, weak panel] in
        if let panel, self?.window === panel { self?.close() }
      })
      .onHover { [weak self, weak panel] inside in
        if let panel { self?.track(panel, hovering: inside, lifetime: lifetime) }
      })
    track(panel, hovering: false, lifetime: lifetime)
    panel.orderFrontRegardless()
  }

  func scan(_ image: CGImage, qr: Bool, model: Model, original: Int?) {
    close()
    let session = ReadingSession()
    reader = session
    let panel = makeWindow(width: 650, height: 296)
    panel.isMovableByWindowBackground = true
    let board = model.copyDestination
    session.scan(image, qr: qr, board: board, original: original) { [weak self, weak session, weak model] outcome in
      guard let self, let session, self.reader === session else { return }
      switch outcome {
      case .copied: self.notice("已复制识别文字")
      case .pending(let text, let issue): self.offer(.text(text, issue), board: board)
      case .retry(let message):
        // A retry starts a fresh selection. Don't retain the old image or
        // capture anything while the user is still deciding.
        self.notice(message) { [weak model] in model?.capture(qr ? .qr : .text) }
      }
    }
    panel.contentView = NSHostingView(rootView: ReadingControls(model: model, standalone: session)
      .padding(8).foregroundStyle(Color.ink).background(Color.cream, in: RoundedRectangle(cornerRadius: 16))
      .onChange(of: session.active) { [weak self] _, active in
        if !active && self?.reader === session { self?.close() }
      })
    panel.orderFrontRegardless()
    panel.makeKeyAndOrderFront(nil)
  }
}

enum CopyOffer {
  case text(String, String)
  case color(EditorColor, String?)

  var issue: String? {
    switch self {
    case .text(_, let message): message
    case .color(_, let message): message
    }
  }
  var width: CGFloat { if case .text = self { 382 } else { issue == nil ? 312 : 444 } }
  var height: CGFloat { if case .text = self { 54 } else { issue == nil ? 54 : 68 } }

  func value(_ format: EditorColor.Format?) -> String {
    switch self {
    case .text(let value, _): value
    case .color(let color, _): color.text(format ?? .hex)
    }
  }

  var failed: Self {
    switch self {
    case .text(let text, _): .text(text, "未能复制，请重试")
    case .color(let color, _): .color(color, "未能复制，请重试")
    }
  }
}

struct CopyOfferView: View {
  let result: CopyOffer
  let copy: (EditorColor.Format?) -> Void
  let close: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      switch result {
      case .text(_, let message):
        Image(systemName: "text.viewfinder").font(.title2).foregroundStyle(Color.studioAccent)
        Text(message)
        Spacer(minLength: 2)
        Button("复制识别文字") { copy(nil) }.buttonStyle(ClayButton(primary: true))
          .help("用刚才识别的文字替换当前剪贴板内容")
      case .color(let color, let issue):
        ClipColorSwatch(color: color).frame(width: 30, height: 30)
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 5) {
            if issue == nil { Text("已复制") }
            Text(color.text(.hex)).font(.system(.body, design: .monospaced))
          }
          if let issue { Text(issue).font(.caption).foregroundStyle(Color.studioDetail).fixedSize() }
        }
        Spacer(minLength: 2)
        if issue != nil { Button("复制 HEX") { copy(.hex) }.buttonStyle(ClayButton()) }
        Button("复制 RGB") { copy(.rgb) }.buttonStyle(ClayButton())
          .help(color.text(.rgb))
      }
      Button(action: close) { Image(systemName: "xmark").frame(width: 22, height: 22) }
        .buttonStyle(.plain).accessibilityLabel("关闭")
    }.lineLimit(1).padding(.horizontal, 12)
      .frame(width: result.width, height: result.height)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
  }
}

extension Model {
  func shotNotice(_ text: String) { shotResult.notice(text) }
}
