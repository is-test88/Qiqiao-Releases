import ServiceManagement
import SwiftUI

struct StartupControls: View {
  let model: Model

  private var settings: LaunchOptions { model.launch }

  private var preview: Bool {
    #if PREVIEW_FIXTURES
      CommandLine.arguments.contains("--snapshot") || CommandLine.arguments.contains("--fixtures")
        || CommandLine.arguments.contains("--startup-custom")
    #else
      false
    #endif
  }

  private var login: SMAppService.Status {
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--startup-custom") { return .requiresApproval }
    #endif
    return settings.login
  }

  private func refresh() {
    guard !preview else { return }
    settings.refreshLogin()
  }

  var body: some View {
    Group {
      VStack(alignment: .leading, spacing: 6) {
        StudioRow("登录时打开七巧") {
          Toggle(
            "登录时打开七巧",
            isOn: Binding(
              get: { login == .enabled || login == .requiresApproval },
              set: { value in
                guard !preview else { return }
                Task { await settings.setLogin(value) }
              })
          ).labelsHidden().disabled(settings.changingLogin)
        }
        if model.editingStartup || settings.changingLogin || !settings.loginError.isEmpty || login == .requiresApproval
          || login == .notFound
        {
          HStack {
            loginHint.fixedSize(horizontal: false, vertical: true)
            if login == .requiresApproval || !settings.loginError.isEmpty {
              Button("查看登录项…") { if !preview { SMAppService.openSystemSettingsLoginItems() } }
            }
          }
        }
      }.toggleStyle(ClaySwitch(hideLabel: true))
    }
    .onAppear { refresh() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    { _ in refresh() }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
      refresh()
    }
  }

  @ViewBuilder private var loginHint: some View {
    if settings.changingLogin {
      ProgressView("正在更新…").controlSize(.small)
    } else if !settings.loginError.isEmpty {
      Label(settings.loginError, systemImage: "exclamationmark.triangle").help(settings.loginError)
    } else if login == .requiresApproval {
      Label("待批准，暂未生效。请检查系统登录项", systemImage: "clock")
    } else if login == .notFound {
      Label(
        Bundle.main.bundleURL.standardizedFileURL.path.hasPrefix("/Applications/")
          ? "系统未找到登录项，请稍后重试" : "请将七巧安装到「应用程序」", systemImage: "exclamationmark.triangle")
    } else {
      Text(login == .enabled ? "登录这台 Mac 后，七巧会自动启动" : "登录这台 Mac 后，需要手动打开七巧")
        .font(WorkspaceType.detail).foregroundStyle(Color.studioDetail)
    }
  }
}
