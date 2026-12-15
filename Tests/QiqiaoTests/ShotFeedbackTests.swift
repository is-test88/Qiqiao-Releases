import Foundation
import Testing
import UserNotifications

@testable import Qiqiao

@MainActor private final class ShotFeedbackFixture {
  let suite = "test.shot.feedback." + UUID().uuidString
  lazy var defaults = UserDefaults(suiteName: suite)!
  var status = UNAuthorizationStatus.notDetermined
  var requests = 0
  var reads = 0
  var sounds = 0
  var haptics = 0
  var posts = [ShotCompletion]()
  var fail = false
  lazy var services = ShotFeedback.Services(
    permission: { [unowned self] in
      reads += 1
      return status
    },
    request: { [unowned self] in
      requests += 1
      if fail { throw CocoaError(.userCancelled) }
      status = .authorized
      return true
    },
    sound: { [unowned self] in sounds += 1 },
    haptic: { [unowned self] in haptics += 1 },
    post: { [unowned self] value in
      if fail { throw CocoaError(.userCancelled) }
      posts.append(value)
    })

  func make() -> ShotFeedback { ShotFeedback(defaults: defaults, services: services) }
  func clear() { defaults.removePersistentDomain(forName: suite) }
}

@MainActor @Test func shotFeedbackStartsSilentAndKeepsChoicesIndependent() async {
  let f = ShotFeedbackFixture()
  defer { f.clear() }
  f.defaults.set(true, forKey: "power.notify.v1")
  let initial = f.make()
  #expect(!initial.notify && !initial.sound && !initial.haptic && !initial.asking)
  await initial.refresh()
  await initial.completed(.saved)
  #expect(f.sounds == 0 && f.haptics == 0 && f.reads == 0 && f.requests == 0 && f.posts.isEmpty)
  f.defaults.set("yes", forKey: "shot.sound.v1")
  f.defaults.set(1, forKey: "shot.haptic.v1")
  f.defaults.set("true", forKey: "shot.notify.v1")
  let shot = f.make()
  #expect(!shot.notify && !shot.sound && !shot.haptic)
  shot.sound = true
  await f.make().completed(.copied)
  #expect(f.sounds == 1 && f.haptics == 0)
  shot.sound = false
  shot.haptic = true
  await f.make().completed(.pinned)
  #expect(f.sounds == 1 && f.haptics == 1 && f.requests == 0 && f.posts.isEmpty)
  await shot.setNotify(false)
  #expect(f.defaults.bool(forKey: "power.notify.v1"))
}

@MainActor @Test func shotFeedbackRechecksPermissionsBeforeEachDelivery() async {
  let f = ShotFeedbackFixture()
  defer { f.clear() }
  let shot = f.make()
  await shot.setNotify(true)
  #expect(shot.notify && !shot.asking && f.requests == 1 && f.reads == 2)
  let restored = f.make()
  await restored.completed(.saved)
  f.status = .provisional
  await restored.completed(.copied)
  await restored.completed(.pinned)
  #expect(f.posts == [.saved, .copied, .pinned] && f.sounds == 0 && f.haptics == 0)
  f.status = .denied
  await restored.completed(.saved)
  #expect(!restored.notify && !f.make().notify && f.posts.count == 3 && !restored.message.isEmpty)
  await restored.setNotify(true)
  #expect(f.requests == 1 && !restored.notify)
  f.status = .authorized
  await restored.refresh()
  #expect(!restored.notify && restored.message.isEmpty)
  await restored.setNotify(true)
  f.status = .notDetermined
  await restored.refresh()
  #expect(!restored.notify && !f.make().notify && f.requests == 1)
}

@MainActor @Test func shotFeedbackFailuresAllowRetryAndNeverSuppressLocalSignals() async {
  let f = ShotFeedbackFixture()
  defer { f.clear() }
  let shot = f.make()
  f.fail = true
  await shot.setNotify(true)
  #expect(!shot.notify && !shot.asking && !shot.message.isEmpty)
  f.fail = false
  await shot.setNotify(true)
  #expect(shot.notify && shot.message.isEmpty)
  shot.sound = true
  shot.haptic = true
  f.fail = true
  await shot.completed(.copied)
  #expect(
    shot.notify && !shot.message.isEmpty && f.sounds == 1 && f.haptics == 1 && f.posts.isEmpty)
  f.fail = false
  await shot.completed(.saved)
  #expect(shot.message.isEmpty && f.posts == [.saved])
}

@MainActor @Test func shotFeedbackRequiresActualGrantAfterPrompt() async {
  let f = ShotFeedbackFixture()
  defer { f.clear() }
  for granted in [false, true] {
    f.services.request = { granted }
    let shot = f.make()
    await shot.setNotify(true)
    #expect(!shot.notify && !shot.asking && !shot.message.isEmpty)
  }
}

@MainActor @Test func shotFeedbackLateGrantCannotUndoSwitchOff() async {
  let f = ShotFeedbackFixture()
  defer { f.clear() }
  weak var active: ShotFeedback?
  f.services.request = { [unowned f] in
    f.requests += 1
    guard f.requests == 1, let shot = active else { return false }
    #expect(shot.asking && !shot.notify)
    await shot.setNotify(true)
    await shot.refresh()
    await shot.completed(.pinned)
    #expect(f.requests == 1 && f.posts.isEmpty)
    await shot.setNotify(false)
    f.status = .authorized
    return true
  }
  let shot = f.make()
  active = shot
  await shot.setNotify(true)
  #expect(
    f.requests == 1 && !shot.asking && !shot.notify && !f.make().notify && shot.message.isEmpty)
}

@MainActor @Test func shotFeedbackStaleDeliveryCannotCrossPreferenceChanges() async {
  let f = ShotFeedbackFixture()
  defer { f.clear() }
  weak var active: ShotFeedback?
  f.services.permission = { [unowned f] in
    f.reads += 1
    if f.reads == 2 {
      await active?.setNotify(false)
      await active?.setNotify(true)
    }
    return .authorized
  }
  let shot = f.make()
  active = shot
  await shot.setNotify(true)
  await shot.completed(.saved)
  #expect(f.reads == 3 && shot.notify && f.posts.isEmpty)
}

@MainActor @Test func shotFeedbackLatePostErrorCannotOverwriteLaterSuccess() async {
  let f = ShotFeedbackFixture()
  defer { f.clear() }
  weak var active: ShotFeedback?
  f.services.post = { [unowned f] value in
    if value == .saved {
      await active?.completed(.copied)
      throw CocoaError(.userCancelled)
    }
    f.posts.append(value)
  }
  let shot = f.make()
  active = shot
  await shot.setNotify(true)
  await shot.completed(.saved)
  #expect(shot.notify && shot.message.isEmpty && f.posts == [.copied])
}

@MainActor @Test func shotFeedbackLatePermissionCheckCannotReplaceLatestNotice() async {
  let f = ShotFeedbackFixture()
  defer { f.clear() }
  weak var active: ShotFeedback?
  f.services.permission = { [unowned f] in
    f.reads += 1
    if f.reads == 2 { await active?.completed(.copied) }
    return .authorized
  }
  let shot = f.make()
  active = shot
  await shot.setNotify(true)
  await shot.completed(.saved)
  #expect(f.posts == [.copied])
}
