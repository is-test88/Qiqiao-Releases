import Foundation
import ServiceManagement
import Testing
import UserNotifications

@testable import Qiqiao

@MainActor private final class LaunchFixture {
  let name = "test.launch." + UUID().uuidString
  lazy var defaults = UserDefaults(suiteName: name)!
  var login = SMAppService.Status.notRegistered
  var permission = UNAuthorizationStatus.notDetermined
  var requests = 0
  var loginWrites = 0
  var fail = false
  var sent = [String]()
  var allow = true
  lazy var service = LaunchOptions.Services(
    loginStatus: { [unowned self] in login },
    changeLogin: { [unowned self] on in
      loginWrites += 1
      if fail { throw CocoaError(.fileWriteNoPermission) }
      login = on ? .requiresApproval : .notRegistered
    },
    permission: { [unowned self] in permission },
    request: { [unowned self] in
      requests += 1
      if fail { throw CocoaError(.fileWriteNoPermission) }
      permission = allow ? .authorized : .denied
      return allow
    },
    post: { [unowned self] in sent.append($0) })
  func options() -> LaunchOptions { LaunchOptions(defaults: defaults, service: service) }
  func clear() { defaults.removePersistentDomain(forName: name) }
}

@MainActor @Test func loginIsReadBackAndNeverInferredFromPreferences() async {
  let f = LaunchFixture()
  defer { f.clear() }
  let o = f.options()
  await o.refresh()
  #expect(!o.wake && !o.registered && !o.notify)
  #expect(f.loginWrites == 0 && f.requests == 0)
  f.fail = true
  await o.setLogin(true)
  #expect(!o.registered && !o.loginError.isEmpty)
  f.fail = false
  await o.setLogin(true)
  #expect(o.registered && o.login == .requiresApproval && o.loginError.isEmpty)
  f.login = .enabled
  await o.refresh()
  #expect(o.login == .enabled)
  await o.setLogin(false)
  #expect(!o.registered && f.loginWrites == 3 && f.requests == 0)
}

@MainActor @Test func launchDoesNotOverrideLowBatteryOrManualSession() {
  let f = LaunchFixture()
  defer { f.clear() }
  let o = f.options()
  let power = Power(readSupply: { Supply(plugged: false, percent: 19) })
  o.apply(to: power)
  #expect(!power.active && power.lastReason == nil)
  o.wake = true
  let restored = f.options()
  #expect(restored.wake)
  restored.apply(to: power)
  #expect(!power.active && power.lastReason != nil)
  let ac = Power(readSupply: { Supply(plugged: true, percent: 50) })
  defer { ac.shutdown() }
  restored.apply(to: ac)
  #expect(ac.active && ac.fromLaunch && !ac.display && !ac.sourceAC)
  #expect((ac.end?.timeIntervalSinceNow ?? 0) > 3590)
  #expect(ac.setDisplay(true) && ac.fromLaunch)
  #expect(ac.start(minutes: 15, display: false) && !ac.fromLaunch)
  let lease = ac.lease
  restored.apply(to: ac)
  #expect(ac.lease == lease && !ac.fromLaunch)
}

@MainActor @Test func notificationDenialAndRevocationStayOff() async {
  let f = LaunchFixture()
  defer { f.clear() }
  let o = f.options()
  f.fail = true
  await o.setNotify(true)
  #expect(!o.notify && !o.notificationError.isEmpty)
  f.fail = false
  f.allow = false
  await o.setNotify(true)
  await o.setNotify(true)
  #expect(!o.notify && f.requests == 2 && o.permission == .denied)
  f.permission = .authorized
  await o.refresh()
  #expect(!o.notify)
  await o.setNotify(true)
  #expect(o.notify && f.options().notify)
  await o.deliver("计时已结束")
  f.permission = .denied
  await o.deliver("撤销后")
  #expect(!o.notify && !f.options().notify && f.sent == ["计时已结束"])
}

@MainActor @Test func onlyAutomaticStopsSignalOnce() async {
  let f = LaunchFixture()
  defer { f.clear() }
  let o = f.options()
  await o.setNotify(true)
  let p = Power(readSupply: { Supply(plugged: true, percent: 90) })
  o.apply(to: p)
  #expect(p.start(minutes: 1, display: false))
  p.stop()
  #expect(p.startUntil(Date.now.addingTimeInterval(1.15), display: false))
  // A busy main actor may resume this test before either overdue task runs.
  // Test delivery on separate turns. Deadline precision is tested below with a fixed clock.
  let stopLimit = ContinuousClock.now.advanced(by: .seconds(6))
  while p.active && ContinuousClock.now < stopLimit {
    try? await Task.sleep(for: .milliseconds(10))
  }
  #expect(!p.active)
  let deliveryLimit = ContinuousClock.now.advanced(by: .seconds(3))
  while f.sent.isEmpty && ContinuousClock.now < deliveryLimit {
    try? await Task.sleep(for: .milliseconds(10))
  }
  await Task.yield()
  #expect(!p.active && f.sent == ["计时已结束"])
  p.stop(reason: "重复")
  await o.setNotify(false)
  #expect(p.start(minutes: 1, display: false))
  p.stop(reason: "关闭后")
  p.shutdown()
  await Task.yield()
  #expect(f.sent == ["计时已结束"] && !f.options().notify && f.requests == 1)
}

@Test func powerDeadlineDoesNotRestartAfterSchedulerDelay() throws {
  let start = ContinuousClock.now
  let now = Date(timeIntervalSinceReferenceDate: 100)
  let later = start.advanced(by: .milliseconds(900))
  for limit in [PowerLimit.duration(start.advanced(by: .seconds(1))),
                PowerLimit.until(now.addingTimeInterval(1))] {
    let end = try #require(limit.deadline(now: now, instant: start))
    #expect(later.duration(to: end) == .milliseconds(100))
    #expect(start.advanced(by: .seconds(2)).duration(to: end) < .zero)
  }
  #expect(PowerLimit.unlimited.deadline() == nil)
}

@MainActor @Test func captureRenamePreservesLastModuleAcrossUpgradesAndRollback() {
  let fixture = LaunchFixture()
  defer { fixture.clear() }
  let options = fixture.options()
  fixture.defaults.set("截图取色", forKey: "workspace.module.v1")
  #expect(options.lastModule == .capture)
  options.lastModule = .capture
  #expect(fixture.defaults.string(forKey: "workspace.module.v1") == "截图取色")
}
