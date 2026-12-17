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

  func updateNotice(_ version: String, review: @escaping @MainActor () -> Void) {
    guard window == nil else { return }
    let panel = makeWindow(width: 368, height: 62)
    panel.contentView = NSHostingView(rootView: HStack(spacing: 12) {
      Image(systemName: "arrow.down.circle.fill").font(.title2).foregroundStyle(Color.studioAccent)
      Text("七巧 \(version) 可用").font(.headline).lineLimit(1)
      Spacer(minLength: 4)
      Button("查看更新") { [weak self] in self?.close(); review() }
        .buttonStyle(ClayButton(primary: true))
      Button("稍后") { [weak self] in self?.close() }.buttonStyle(.plain)
    }.padding(.horizontal, 16).frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)))
    panel.orderFrontRegardless()
    timer = Task { [weak self] in
      try? await Task.sleep(for: .seconds(9))
      if !Task.isCancelled { self?.close() }
    }
  }

  // Keep the exact exported pixels for the lifetime of the action. A subsequent
  // copy in another app must neither replace this image nor be overwritten.
  func copied(_ text: String, png: Data, model: Model) {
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
      model.shelveScreenshot(png) { [weak self] message in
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
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)))
    panel.orderFrontRegardless()
    timer = Task { [weak self] in
      try? await Task.sleep(for: .seconds(4))
      if !Task.isCancelled { self?.close() }
    }
  }

  func shelveCopiedShot() { shelve?() }

  func notice(_ text: String, shareable: Bool = false) {
    close()
    let panel = makeWindow(width: 410, height: 54)
    if shareable { panel.sharingType = .readOnly }
    panel.ignoresMouseEvents = true
    panel.contentView = NSHostingView(rootView: Text(verbatim: text).foregroundStyle(Color.ink)
      .padding(.horizontal, 12).frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.cream, in: RoundedRectangle(cornerRadius: 14)))
    panel.orderFrontRegardless()
    timer = Task { [weak self] in
      try? await Task.sleep(for: .seconds(2))
      if !Task.isCancelled { self?.close() }
    }
  }

  func scan(_ image: CGImage, qr: Bool, model: Model, original: Int?) {
    close()
    let session = ReadingSession()
    reader = session
    let panel = makeWindow(width: 650, height: 296)
    panel.isMovableByWindowBackground = true
    session.scan(image, qr: qr, board: .general, original: original) { [weak self, weak session] text in
      guard let self, let session, self.reader === session else { return }
      self.notice(text)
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

extension Model {
  func shotNotice(_ text: String) { shotResult.notice(text) }
}
