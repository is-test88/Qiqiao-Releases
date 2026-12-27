import SwiftUI

@MainActor
final class FirstUse: NSObject, NSWindowDelegate {
  static let shared = FirstUse()
  static let seenKey = "permissions.welcome.dismissed.v1"
  private(set) var window: NSWindow?
  var onStart: () -> Void = {}
  var onExplore: () -> Void = {}
  var isVisible: Bool { window?.isVisible == true }

  static func shouldOffer(_ defaults: UserDefaults, trusted: Bool, recording: Bool) -> Bool {
    !defaults.bool(forKey: seenKey) && !(trusted && recording)
  }

  func offer() {
    guard Bundle.main.bundleURL.pathExtension == "app", !AppEnvironment.sandboxed,
      !UserDefaults.standard.bool(forKey: Self.seenKey),
      Self.shouldOffer(.standard, trusted: AXIsProcessTrusted(), recording: CGPreflightScreenCaptureAccess())
    else { return }
    show()
  }

  func show() {
    let guide = prepareWindow()
    NSApp.activate()
    guide.makeKeyAndOrderFront(nil)
  }

  // Preparing the window must not activate a background test runner.
  func prepareWindow() -> NSWindow {
    if let window { return window }
    let host = NSHostingController(rootView: FirstUsePage(
      finish: { [weak self] ready in self?.finish(ready: ready) },
      explore: { [weak self] in self?.explore() }))
    let guide = NSWindow(contentViewController: host)
    guide.styleMask = [.titled, .closable, .fullSizeContentView]
    guide.title = "欢迎使用七巧"
    guide.titleVisibility = .hidden
    guide.titlebarAppearsTransparent = true
    guide.isReleasedWhenClosed = false
    guide.delegate = self
    guide.center()
    window = guide
    return guide
  }

  func explore() {
    guard window != nil else { return }
    finish(ready: false)
    onExplore()
  }

  func finish(ready: Bool) {
    guard let guide = window else { return }
    guide.orderOut(nil)
    guide.close()
    if ready { onStart() }
  }

  func windowWillClose(_ notification: Notification) {
    guard let closing = notification.object as? NSWindow, closing === window else { return }
    UserDefaults.standard.set(true, forKey: Self.seenKey)
    window = nil
  }
}

struct FirstUsePage: View {
  let finish: (Bool) -> Void
  let explore: () -> Void
  private let permissions: () -> (Bool, Bool)
  @State private var trusted: Bool
  @State private var recording: Bool
  private var ready: Bool { trusted && recording }

  init(finish: @escaping (Bool) -> Void, explore: @escaping () -> Void,
       permissions: @escaping () -> (Bool, Bool) = { (AXIsProcessTrusted(), CGPreflightScreenCaptureAccess()) }) {
    self.finish = finish
    self.explore = explore
    self.permissions = permissions
    let (access, capture) = permissions()
    _trusted = State(initialValue: access)
    _recording = State(initialValue: capture)
  }

  private func refresh() {
    let (access, capture) = permissions()
    if trusted != access { trusted = access }
    if recording != capture { recording = capture }
  }

  @ViewBuilder private func row(_ pane: PermissionPane, _ purpose: String, _ allowed: Bool) -> some View {
    let content = HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text(pane.title).font(.headline)
        Text(purpose).foregroundStyle(.secondary).font(.callout)
      }
      Spacer(minLength: 4)
      if allowed {
        Label("已开启", systemImage: "checkmark").foregroundStyle(.secondary)
      } else {
        Text("去设置").foregroundStyle(Color.studioAccent)
      }
    }
    .padding(.horizontal, 16).frame(minHeight: 70)
    .background(Color.studioPanel, in: RoundedRectangle(cornerRadius: 12))
    .contentShape(Rectangle())
    if allowed {
      content.accessibilityElement(children: .combine)
    } else {
      Button { pane.open() } label: { content }
        .buttonStyle(SoftPress(raised: false))
        .accessibilityLabel("设置" + pane.title).accessibilityHint(purpose)
        .help("打开系统设置，在「\(pane.title)」中允许七巧。列表里没有七巧时，可从「应用程序」添加。")
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(spacing: 14) {
        PaperIllustration(scene: .bird, unit: 8).frame(width: 68, height: 68).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 5) {
          Text("欢迎使用七巧").font(.system(size: 24, weight: .bold))
          Text(ready ? "右键点菜单栏中的七巧图标可打开设置。" : "暂存文件和保持唤醒无需授权。")
            .foregroundStyle(.secondary)
        }
      }
      VStack(spacing: 8) {
        row(.accessibility, "切换窗口、管理菜单栏和自动粘贴", trusted)
        row(.screen, "截图、取色、识别屏幕文字和预览窗口", recording)
      }
      HStack {
        if !ready { Button("刷新状态", action: refresh) }
        Spacer()
        if !ready { Button("稍后设置") { finish(false) }.keyboardShortcut(.cancelAction) }
        Button(ready ? "开始使用" : "先试试暂存架") {
          if ready { finish(true) } else { explore() }
        }
        .controlSize(.large)
        .buttonStyle(ClayButton(primary: true))
        .keyboardShortcut(.defaultAction)
        .allowsWindowActivationEvents(true)
      }
    }.tint(Color.studioAccent).padding(28).padding(.top, 10).frame(width: 510)
      .background(Color.studioCanvas.ignoresSafeArea())
      .environment(\.studio, true)
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
  }
}
