import Foundation
import Testing

@testable import Qiqiao

@MainActor private final class FakeCycleKeys {
  var front = "example.editor"
  var registered = Set<UInt32>()
  var attempts = 0
  var rejectReverse = false
  var steps = [Int]()
  var suspended = 0

  func manager(_ defaults: UserDefaults) -> Shortcut {
    let manager = Shortcut(
      defaults: defaults, reserved: { [] }, foreground: { self.front },
      registerCycleKey: { _, _, id in
        self.attempts += 1
        if self.rejectReverse && !id.isMultiple(of: 2) { return nil }
        self.registered.insert(id)
        return { _ = self.registered.remove(id) }
      })
    manager.cycle = { self.steps.append($0) }
    manager.cycleSuspended = { self.suspended += 1 }
    return manager
  }
}

@MainActor @Test func cyclePauseKeepsPreferenceButDropsBothKeysAndDelayedEvents() throws {
  let suite = "local.qiqiao.cycle." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  var rules = CycleRules()
  try rules.add(CycleRule(bundle: "example.Game", name: "游戏", pause: true))
  try rules.save(defaults)
  let fake = FakeCycleKeys()
  let manager = fake.manager(defaults)
  defer { manager.stop() }
  manager.setCycling(true)
  #expect(manager.cycleRules == rules)
  let original = manager.cycleBaseID
  #expect(fake.registered == [original, original + 1])
  manager.dispatchCycle(original)
  manager.dispatchCycle(original + 1)
  #expect(fake.steps == [1, -1])

  // An event may reach the handler before the foreground notification.
  fake.front = "example.game"
  manager.dispatchCycle(original)
  manager.cycleForegroundChanged()
  #expect(manager.cycleRequested && manager.cyclePaused && !manager.cycling)
  #expect(!manager.cycleConflict && fake.suspended == 1 && fake.registered.isEmpty)
  #expect(defaults.bool(forKey: "windowCycle.v1"))
  fake.front = "example.editor"
  manager.cycleForegroundChanged()
  manager.cycleForegroundChanged()
  #expect(manager.cycling && !manager.cyclePaused && fake.attempts == 4)
  manager.dispatchCycle(original)
  manager.dispatchCycle(original + 1)
  manager.dispatchCycle(manager.cycleBaseID)
  #expect(fake.steps == [1, -1, 1])

  fake.front = "example.game"
  manager.cycleForegroundChanged()
  manager.stop()
  manager.restore()
  #expect(manager.cyclePaused && manager.cycleRequested && fake.registered.isEmpty)
  manager.setCycling(false)
  fake.front = "example.editor"
  manager.cycleForegroundChanged()
  manager.refreshCycleRules()
  manager.restore()
  #expect(!manager.cycleRequested && !manager.cycling && !manager.cyclePaused)
  #expect(fake.registered.isEmpty && fake.attempts == 4)
}

@MainActor @Test func cyclePauseRuleRepairAndConflictRollback() throws {
  let suite = "local.qiqiao.cycle." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let fake = FakeCycleKeys()
  let manager = fake.manager(defaults)
  defer { manager.stop() }
  manager.setCycling(true)
  let damaged = Data("invalid".utf8)
  defaults.set(damaged, forKey: CycleRules.key)
  manager.refreshCycleRules()
  #expect(manager.cyclePaused && manager.cycleRulesDamaged && !manager.cycling)
  #expect(manager.cycleRules == nil)
  #expect(fake.registered.isEmpty && fake.suspended == 1)
  #expect(defaults.data(forKey: CycleRules.key) == damaged)
  CycleRules.reset(defaults)
  var rules = CycleRules()
  try rules.add(CycleRule(bundle: fake.front, name: "编辑器", pause: true))
  try rules.save(defaults)
  manager.refreshCycleRules()
  #expect(!manager.cycleRulesDamaged && manager.cyclePaused && fake.attempts == 2)
  fake.rejectReverse = true
  fake.front = "example.other"
  manager.cycleForegroundChanged()
  #expect(!manager.cycling && manager.cycleConflict && !manager.cyclePaused)
  #expect(fake.registered.isEmpty && fake.attempts == 4)
  fake.rejectReverse = false
  manager.cycleForegroundChanged()
  #expect(fake.attempts == 4)
  manager.retry()
  #expect(manager.cycling && fake.registered.count == 2 && !manager.cycleConflict)
  manager.stop()
  manager.refreshCycleRules()
  manager.cycleForegroundChanged()
  #expect(fake.registered.isEmpty && !manager.cycling && fake.attempts == 6)
  #expect(defaults.bool(forKey: "windowCycle.v1"))
}
