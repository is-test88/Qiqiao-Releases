import Foundation
import ServiceManagement
import Testing

@testable import Qiqiao

@MainActor private final class LoginProbe {
  let name = "login.refresh." + UUID().uuidString
  lazy var defaults = UserDefaults(suiteName: name)!
  var status: SMAppService.Status = .notRegistered
  var writes: [Bool] = []
  var reads = 0
  var change: @MainActor () async throws -> Void = {}
  lazy var options = LaunchOptions(
    defaults: defaults,
    service: .init(
      loginStatus: { [unowned self] in
        reads += 1
        return status
      },
      changeLogin: { [unowned self] on in
        writes.append(on)
        try await change()
      },
      permission: {
        Issue.record("登录项刷新不应读取通知设置")
        return .denied
      },
      request: {
        Issue.record("登录项刷新不应申请通知授权")
        return false
      },
      post: { _ in Issue.record("登录项刷新不应发送通知") }))

  func clear() { defaults.removePersistentDomain(forName: name) }
}

@Test @MainActor func loginRefreshReconcilesApprovalAndRevocationWithoutNotifications() async {
  let probe = LoginProbe()
  defer { probe.clear() }
  probe.defaults.set(true, forKey: "power.notify.v1")
  let options = probe.options
  probe.change = { throw CocoaError(.fileWriteNoPermission) }
  await options.setLogin(true)
  #expect(!options.loginError.isEmpty)
  options.refreshLogin()
  #expect(!options.loginError.isEmpty)
  probe.status = .requiresApproval
  options.refreshLogin()
  #expect(options.loginError.isEmpty && options.registered && !options.loginEnabled)
  await options.setLogin(true)
  #expect(probe.writes == [true])
  await options.setLogin(false)
  #expect(!options.loginError.isEmpty && options.registered)
  probe.status = .enabled
  options.refreshLogin()
  #expect(options.loginEnabled && options.loginError.isEmpty)
  await options.setLogin(false)
  #expect(!options.loginError.isEmpty)
  probe.status = .notRegistered
  options.refreshLogin()
  #expect(!options.registered && !options.loginEnabled && options.loginError.isEmpty)
  probe.status = .notFound
  options.refreshLogin()
  #expect(options.login == .notFound && !options.registered)
  #expect(probe.writes == [true, false, false])
  #expect(options.notify && options.permission == .notDetermined)
}

@Test @MainActor func loginChangeSerializesRequestsAndReadsBackEvenAfterCancellation() async {
  let probe = LoginProbe()
  defer { probe.clear() }
  let options = probe.options
  probe.change = { [unowned probe] in
    probe.status = .requiresApproval
    probe.options.refreshLogin()
    await probe.options.setLogin(false)
    await probe.options.setLogin(true)
    #expect(probe.reads == 1 && probe.options.changingLogin)
    #expect(probe.options.login == .notRegistered)
    probe.status = .enabled
    withUnsafeCurrentTask { $0?.cancel() }
    try Task.checkCancellation()
  }
  let change = Task { await options.setLogin(true) }
  await change.value
  #expect(change.isCancelled)
  #expect(probe.reads == 2 && probe.writes == [true])
  #expect(!options.changingLogin && options.loginEnabled && options.loginError.isEmpty)
  let cancelled = Task { @MainActor in await options.setLogin(false) }
  cancelled.cancel()
  await cancelled.value
  #expect(probe.writes == [true] && !options.changingLogin)
  probe.change = { [unowned probe] in
    probe.status = .notRegistered
    throw CocoaError(.fileWriteNoPermission)
  }
  await options.setLogin(false)
  #expect(!options.registered && options.loginError.isEmpty)
  probe.change = {}
  await options.setLogin(true)
  #expect(!options.registered && !options.loginError.isEmpty)
}

@Test @MainActor func launchOnlyTrustsBooleanPreferencesAndRepairsOnSave() async throws {
  let keys = ["launch.wake.v1", "power.notify.v1"]
  let service = LaunchOptions.Services(
    loginStatus: { .notRegistered },
    changeLogin: { _ in Issue.record("偏好设置不应改变系统登录项") },
    permission: { .authorized },
    request: {
      Issue.record("不应申请授权")
      return false
    },
    post: { _ in Issue.record("不应发送通知") })
  for invalid in [0, 1, 2, "true", "YES", "1", 1.0] as [Any] {
    let probe = LoginProbe()
    defer { probe.clear() }
    let defaults = probe.defaults
    for key in keys { defaults.set(invalid, forKey: key) }
    let options = LaunchOptions(defaults: defaults, service: service)
    #expect(!options.wake && !options.notify)
    for key in keys {
      let raw = try #require(defaults.object(forKey: key))
      #expect(CFGetTypeID(raw as AnyObject) != CFBooleanGetTypeID())
    }
    for value in [true, false] {
      options.wake = value
      await options.setNotify(value)
      for key in keys {
        let saved = try #require(defaults.object(forKey: key) as? NSNumber)
        #expect(CFGetTypeID(saved) == CFBooleanGetTypeID() && saved.boolValue == value)
      }
      let restored = LaunchOptions(defaults: defaults, service: service)
      #expect(restored.wake == value && restored.notify == value)
    }
  }
}
