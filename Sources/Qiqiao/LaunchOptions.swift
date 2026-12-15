import Foundation
import Observation
import ServiceManagement
import UserNotifications

final class WakeBanner: NSObject, UNUserNotificationCenterDelegate {
  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    [.banner, .list]
  }
}

@MainActor @Observable final class LaunchOptions {
  struct Services {
    var loginStatus: @MainActor () -> SMAppService.Status = { SMAppService.mainApp.status }
    var changeLogin: @MainActor (Bool) async throws -> Void = { enabled in
      if enabled {
        try SMAppService.mainApp.register()
      } else {
        try await SMAppService.mainApp.unregister()
      }
    }
    var permission: @MainActor () async -> UNAuthorizationStatus = {
      guard Bundle.main.bundleIdentifier != nil else { return .denied }
      return await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
    var request: @MainActor () async throws -> Bool = {
      try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
    }
    var post: @MainActor (String) async throws -> Void = { reason in
      let content = UNMutableNotificationContent()
      content.title = "保持唤醒已结束"
      content.body = reason
      try await UNUserNotificationCenter.current().add(
        UNNotificationRequest(identifier: "power.end", content: content, trigger: nil))
    }
  }
  private let service: Services
  private let defaults: UserDefaults
  private(set) var login: SMAppService.Status = .notRegistered
  private(set) var permission: UNAuthorizationStatus = .notDetermined
  private(set) var changingLogin = false
  private(set) var asking = false
  private(set) var loginError = ""
  private(set) var notificationError = ""
  private var revision = 0
  private var preferenceVersion = 0
  var lastModule: Module {
    get {
      guard let name = defaults.string(forKey: "workspace.module.v1") else { return .paste }
      return name == "截图取色" ? .capture : Module(rawValue: name) ?? .paste
    }
    set { defaults.set(newValue == .capture ? "截图取色" : newValue.rawValue, forKey: "workspace.module.v1") }
  }
  private static let workspaceKey = "launch.workspaceSize.v1"

  var preferredWorkspaceSize: CGSize? {
    guard let values = defaults.array(forKey: Self.workspaceKey) as? [NSNumber],
      values.count == 2,
      values.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() && $0.doubleValue.isFinite })
    else { return nil }
    let size = CGSize(width: values[0].doubleValue, height: values[1].doubleValue)
    guard size.width >= WorkspaceWindow.minimum.width, size.height >= WorkspaceWindow.minimum.height
    else { return nil }
    return size
  }

  func rememberWorkspaceSize(_ size: CGSize) {
    guard size.width.isFinite, size.height.isFinite,
      size.width >= WorkspaceWindow.minimum.width, size.height >= WorkspaceWindow.minimum.height
    else { return }
    defaults.set([Double(size.width), Double(size.height)], forKey: Self.workspaceKey)
  }

  var wake: Bool { didSet { persist(wake, forKey: "launch.wake.v1") } }
  private(set) var notify: Bool { didSet { persist(notify, forKey: "power.notify.v1") } }

  init(defaults: UserDefaults = .standard, service: Services = Services()) {
    self.defaults = defaults
    self.service = service
    func enabled(_ key: String) -> Bool {
      guard let value = defaults.object(forKey: key) as? NSNumber,
        CFGetTypeID(value) == CFBooleanGetTypeID()
      else { return false }
      return value.boolValue
    }
    wake = enabled("launch.wake.v1")
    notify = enabled("power.notify.v1")
  }

  private func persist(_ value: Bool, forKey key: String) {
    // An integer 0/1 can compare equal to a Boolean and suppress the replacement.
    if let old = defaults.object(forKey: key) as? NSNumber, CFGetTypeID(old) != CFBooleanGetTypeID()
    {
      defaults.removeObject(forKey: key)
    }
    defaults.set(value, forKey: key)
  }

  func apply(to power: Power) {
    power.ended = { [weak self] reason in
      guard let self, notify else { return }
      Task { await self.deliver(reason) }
    }
    if wake { power.startOnLaunch() }
  }
  // Pending registrations can be removed, but cannot start the app yet.
  var loginEnabled: Bool { login == .enabled }
  var registered: Bool { loginEnabled || login == .requiresApproval }

  func refreshLogin() {
    // The in-flight mutation owns its final read. Avoid exposing intermediate states.
    guard !changingLogin else { return }
    let current = service.loginStatus()
    if login != current {
      login = current
      loginError = ""
    }
  }

  func setLogin(_ on: Bool) async {
    guard !changingLogin else { return }
    refreshLogin()
    guard !Task.isCancelled else { return }
    loginError = ""
    guard on != registered else { return }
    changingLogin = true
    defer { changingLogin = false }
    var failed = false
    do {
      try await service.changeLogin(on)
    } catch {
      failed = true
    }
    // Service Management may commit even when the awaiting task throws or is cancelled.
    login = service.loginStatus()
    if on != registered && !Task.isCancelled {
      loginError = failed ? "更改失败，请检查“系统设置 → 通用 → 登录项”" : "登录项未生效，请在系统设置中检查"
    }
  }

  func refresh() async {
    refreshLogin()
    guard !asking else { return }
    revision += 1
    let token = revision
    let status = await service.permission()
    guard token == revision else { return }
    permission = status
    if !allowed { notify = false }
  }
  private var allowed: Bool { permission == .authorized || permission == .provisional }
  func setNotify(_ on: Bool) async {
    guard !asking else { return }
    revision += 1
    preferenceVersion += 1
    notificationError = ""
    notify = false
    guard on else { return }
    asking = true
    defer { asking = false }
    permission = await service.permission()
    if permission == .notDetermined {
      do {
        guard try await service.request() else {
          permission = await service.permission()
          return
        }
        permission = await service.permission()
      } catch {
        notificationError = "无法申请通知，请稍后重试"
        return
      }
    }
    notify = allowed
  }
  func deliver(_ reason: String) async {
    guard notify else { return }
    let token = preferenceVersion
    let status = await service.permission()
    guard notify, token == preferenceVersion else { return }
    permission = status
    guard allowed else {
      notify = false
      return
    }
    do { try await service.post(reason) } catch { notificationError = "发送失败，请检查系统通知设置" }
  }
}
