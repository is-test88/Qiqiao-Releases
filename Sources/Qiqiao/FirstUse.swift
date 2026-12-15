import SwiftUI

@MainActor
final class FirstUse: NSObject, NSWindowDelegate {
  static let shared = FirstUse()
  static let seenKey = "permissions.welcome.dismissed.v1"
  private var window: NSWindow?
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
    if window == nil {
      let host = NSHostingController(rootView: FirstUsePage { [weak self] in self?.window?.close() })
      let w = NSWindow(contentViewController: host)
      w.styleMask = [.titled, .closable, .fullSizeContentView]
      w.title = "欢迎使用七巧"
      w.titleVisibility = .hidden
      w.titlebarAppearsTransparent = true
      w.isReleasedWhenClosed = false
      w.delegate = self
      w.center()
      window = w
    }
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate()
  }

  func windowWillClose(_ notification: Notification) {
    UserDefaults.standard.set(true, forKey: Self.seenKey)
    window = nil
  }
}

private struct FirstUsePage: View {
  let finish: () -> Void
  @State private var trusted = AXIsProcessTrusted()
  @State private var recording = CGPreflightScreenCaptureAccess()
  private var ready: Bool { trusted && recording }

  private func refresh() {
    trusted = AXIsProcessTrusted()
    recording = CGPreflightScreenCaptureAccess()
  }

  private func row(_ pane: PermissionPane, _ icon: String, _ purpose: String, _ allowed: Bool) -> some View {
    HStack(spacing: 14) {
      Image(systemName: icon).font(.system(size: 23)).foregroundStyle(.teal).frame(width: 32)
      VStack(alignment: .leading, spacing: 5) {
        Text(pane.title).font(.headline)
        Text(purpose).foregroundStyle(.secondary).font(.callout)
      }
      Spacer()
      if allowed {
        Label("已开启", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
      } else {
        Button("去设置") { pane.open() }.accessibilityLabel("设置" + pane.title)
      }
    }.padding(16).background(.background, in: RoundedRectangle(cornerRadius: 14))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      HStack(spacing: 12) {
        Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 68, height: 68)
        VStack(alignment: .leading, spacing: 5) {
          Text("欢迎使用七巧").font(.system(size: 24, weight: .bold))
          Text("按需开启权限，稍后也可以在「七巧设置」里调整。").foregroundStyle(.secondary)
        }
      }
      row(.accessibility, "accessibility", "切换到具体窗口、操作菜单栏和自动粘贴", trusted)
      row(.screen, "rectangle.dashed.badge.record", "截图、取色、识别屏幕文字和预览窗口", recording)
      VStack(alignment: .leading, spacing: 6) {
        Text(ready ? "设置完成" : "点「去设置」后，打开七巧旁的开关。").font(.headline)
        Text(ready ? "右键点菜单栏的七巧图标打开设置，按 ⇧⌘V 查看剪贴板。" :
          "列表里没有七巧？把悬浮窗中的七巧拖进列表，或点「＋」从「应用程序」添加。若系统提示重新打开，请按提示操作。")
          .foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
      }.padding(.horizontal, 4)
      HStack {
        if !ready { Button("刷新状态", action: refresh) }
        Spacer()
        Button(ready ? "开始使用" : "稍后设置", action: finish).keyboardShortcut(.defaultAction)
      }
    }.padding(28).padding(.top, 10).frame(width: 510)
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
  }
}
