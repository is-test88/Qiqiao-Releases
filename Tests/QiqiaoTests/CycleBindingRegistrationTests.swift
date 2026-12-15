import Carbon
import Foundation
import Testing

@testable import Qiqiao

@MainActor private final class BindingRegistrar {
  let docs = CycleBinding(letter: "D", appsOnly: false, order: .newest)
  let apps = CycleBinding(letter: "F", appsOnly: true, order: .oldest)
  let tab = UInt32(kVK_Tab)
  let d = UInt32(kVK_ANSI_D)
  let f = UInt32(kVK_ANSI_F)
  var front = "example.work"
  var rejectReverse: UInt32?
  var ids: [ReservedShortcut: UInt32] = [:]
  var released: [UInt32] = []
  var attempts: [ReservedShortcut] = []
  var primary: [Int] = []
  var secondary: [CycleBinding] = []
  var steps: [Int] = []

  func key(_ code: UInt32, reverse: Bool = false) -> ReservedShortcut {
    ReservedShortcut(code: code, flags: UInt32(reverse ? optionKey | shiftKey : optionKey))
  }

  func pair(_ code: UInt32) throws -> [UInt32] {
    let forward = try #require(ids[key(code)])
    let backward = try #require(ids[key(code, reverse: true)])
    try #require(forward != backward)
    return [forward, backward]
  }

  func exercise(_ body: (Shortcut, UserDefaults) throws -> Void) throws {
    let suite = "local.qiqiao.binding." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = Shortcut(
      defaults: defaults, reserved: { [] }, foreground: { self.front },
      registerCycleKey: { [self] code, flags, id in
        let chord = ReservedShortcut(code: code, flags: flags)
        attempts.append(chord)
        if rejectReverse == code && chord == key(code, reverse: true) { return nil }
        guard ids[chord] == nil, !ids.values.contains(id) else {
          Issue.record("重复占用按键或事件编号")
          return nil
        }
        ids[chord] = id
        return { [self] in
          let removed = ids.removeValue(forKey: chord)
          #expect(removed == id)
          released.append(code)
        }
      })
    manager.cycle = { self.primary.append($0) }
    manager.bindingCycle = { binding, step in
      self.secondary.append(binding)
      self.steps.append(step)
    }
    defer {
      manager.stop()
      #expect(ids.isEmpty)
    }
    try body(manager, defaults)
  }
}

@MainActor @Test func cycleBindingWorksWithoutMainAndSurvivesStopRestore() throws {
  let keys = BindingRegistrar()
  try keys.exercise { manager, defaults in
    try #require(manager.updateCycleBindings([keys.docs]) == nil)
    #expect(!manager.cycleRequested && !manager.cycling && !manager.bindingsDamaged)
    #expect(manager.bindingConflicts.isEmpty && manager.cycleBindings == [keys.docs])
    #expect(!defaults.bool(forKey: "windowCycle.v1") && keys.ids.count == 2)
    let old = try keys.pair(keys.d)
    for id in old { manager.dispatchCycle(id) }
    #expect(keys.steps == [1, -1] && keys.secondary == [keys.docs, keys.docs])
    manager.stop()
    manager.cycleForegroundChanged()
    #expect(keys.ids.isEmpty)
    for id in old { manager.dispatchCycle(id) }
    manager.restore()
    #expect(!manager.cycling && !manager.cycleRequested)
    #expect(manager.cycleBindings == [keys.docs] && keys.ids.count == 2)
    for id in old { manager.dispatchCycle(id) }
    #expect(keys.steps == [1, -1])
    let restored = try keys.pair(keys.d)
    manager.dispatchCycle(restored[0])
    #expect(keys.steps == [1, -1, 1] && keys.primary.isEmpty)
  }
}

@MainActor @Test func cycleBindingDispatchesEachGroupAndResetsOnlySecondaryKeys() throws {
  let keys = BindingRegistrar()
  try keys.exercise { manager, _ in
    manager.setCycling(true)
    try #require(manager.updateCycleBindings([keys.docs, keys.apps]) == nil)
    #expect(manager.cycling && manager.cycleRequested && keys.ids.count == 6)
    let tab = try keys.pair(keys.tab)
    let docs = try keys.pair(keys.d)
    let apps = try keys.pair(keys.f)
    for id in [tab[0], docs[1], apps[0], tab[1], apps[1], docs[0]] { manager.dispatchCycle(id) }
    #expect(keys.primary == [1, -1])
    #expect(keys.secondary == [keys.docs, keys.apps, keys.apps, keys.docs])
    #expect(keys.steps == [-1, 1, -1, 1])
    manager.setCycling(false)
    #expect(!manager.cycling && !manager.cycleRequested && keys.ids.count == 4)
    for id in tab { manager.dispatchCycle(id) }
    let remaining = try keys.pair(keys.f)
    manager.dispatchCycle(remaining[1])
    #expect(keys.primary == [1, -1] && keys.secondary.last == keys.apps)
    #expect(keys.steps == [-1, 1, -1, 1, -1])
    manager.setCycling(true)
    let stale = try keys.pair(keys.d) + keys.pair(keys.f)
    manager.resetCycleBindings()
    #expect(manager.cycling && manager.cycleRequested && keys.ids.count == 2)
    #expect(manager.cycleBindings.isEmpty && manager.bindingConflicts.isEmpty)
    for id in stale { manager.dispatchCycle(id) }
    manager.dispatchCycle(manager.cycleBaseID)
    #expect(keys.primary == [1, -1, 1] && keys.steps.count == 5)
    manager.stop()
    manager.restore()
    #expect(manager.cycling && manager.cycleBindings.isEmpty && keys.ids.count == 2)
  }
}

@MainActor @Test func cycleBindingReverseConflictRollsBackOnlyFailedPairAndRetries() throws {
  let keys = BindingRegistrar()
  try keys.exercise { manager, defaults in
    manager.setCycling(true)
    keys.rejectReverse = keys.d
    try #require(manager.updateCycleBindings([keys.docs, keys.apps]) == nil)
    #expect(manager.cycleBindings == [keys.docs, keys.apps])
    #expect(try CycleBinding.load(defaults) == [keys.docs, keys.apps])
    #expect(manager.bindingConflicts == ["D"] && manager.cycling && !manager.cycleConflict)
    #expect(keys.ids.count == 4 && keys.released.contains(keys.d))
    #expect(keys.ids[keys.key(keys.d)] == nil && keys.ids[keys.key(keys.d, reverse: true)] == nil)
    let tab = try keys.pair(keys.tab)
    let apps = try keys.pair(keys.f)
    let attempts = keys.attempts.count
    manager.dispatchCycle(tab[0])
    manager.dispatchCycle(apps[1])
    #expect(keys.primary == [1] && keys.secondary == [keys.apps] && keys.steps == [-1])
    #expect(keys.attempts.count == attempts)
    keys.rejectReverse = nil
    manager.retry()
    #expect(manager.bindingConflicts.isEmpty && keys.ids.count == 6)
    let docs = try keys.pair(keys.d)
    manager.dispatchCycle(docs[0])
    #expect(keys.secondary == [keys.apps, keys.docs] && keys.steps == [-1, 1])
  }
}

@MainActor @Test func cycleBindingDamagedPreferencesLeaveMainPairAvailableUntilReset() throws {
  let keys = BindingRegistrar()
  try keys.exercise { manager, defaults in
    let invalid = Data("invalid".utf8)
    defaults.set(invalid, forKey: CycleBinding.key)
    defaults.set(true, forKey: "windowCycle.v1")
    manager.restore()
    #expect(manager.bindingsDamaged && manager.cycleBindings.isEmpty)
    #expect(manager.cycling && keys.ids.count == 2)
    #expect(manager.updateCycleBindings([keys.docs]) != nil)
    #expect(defaults.data(forKey: CycleBinding.key) == invalid)
    manager.resetCycleBindings()
    #expect(!manager.bindingsDamaged && manager.cycling)
    try #require(manager.updateCycleBindings([keys.docs]) == nil)
    let docs = try keys.pair(keys.d)
    manager.dispatchCycle(docs[0])
    #expect(keys.secondary == [keys.docs] && keys.steps == [1])
  }
}

@MainActor @Test func cycleBindingPrimaryConflictDoesNotDisableSecondary() throws {
  let keys = BindingRegistrar()
  try keys.exercise { manager, _ in
    keys.rejectReverse = keys.tab
    manager.setCycling(true)
    try #require(manager.updateCycleBindings([keys.apps]) == nil)
    #expect(manager.cycleRequested && !manager.cycling && manager.cycleConflict)
    #expect(manager.bindingConflicts.isEmpty && keys.ids.count == 2)
    let apps = try keys.pair(keys.f)
    manager.dispatchCycle(apps[0])
    #expect(keys.secondary == [keys.apps] && keys.steps == [1])
    keys.rejectReverse = nil
    manager.retry()
    #expect(manager.cycling && !manager.cycleConflict && keys.ids.count == 4)
    #expect(keys.primary.isEmpty)
  }
}

@MainActor @Test(arguments: [false, true])
func cycleBindingPauseRejectsQueuedEventsAcrossForegroundChanges(primary: Bool) throws {
  let keys = BindingRegistrar()
  try keys.exercise { manager, defaults in
    var rules = CycleRules()
    try rules.add(CycleRule(bundle: "example.game", name: "游戏", pause: true))
    try rules.save(defaults)
    if primary { manager.setCycling(true) }
    try #require(manager.updateCycleBindings([keys.docs, keys.apps]) == nil)
    let old = Array(keys.ids.values)
    try #require(old.count == (primary ? 6 : 4))
    let docs = try keys.pair(keys.d)
    keys.front = "example.Game"
    manager.dispatchCycle(docs[0])
    #expect(manager.cyclePaused && !manager.cycling && keys.ids.isEmpty)
    #expect(manager.cycleRequested == primary && manager.bindingConflicts.isEmpty)
    manager.stop()
    manager.restore()
    #expect(manager.cyclePaused && keys.ids.isEmpty)
    keys.front = "example.work"
    manager.cycleForegroundChanged()
    manager.cycleForegroundChanged()
    #expect(!manager.cyclePaused && manager.cycling == primary && keys.ids.count == old.count)
    for id in old { manager.dispatchCycle(id) }
    #expect(keys.primary.isEmpty && keys.steps.isEmpty)
    let current = try keys.pair(keys.f)
    manager.dispatchCycle(current[1])
    #expect(keys.secondary == [keys.apps] && keys.steps == [-1])
  }
}

@MainActor @Test func cycleBindingAllLettersAndEditRetiresOnlyChangedPair() throws {
  let keys = BindingRegistrar()
  try keys.exercise { manager, _ in
    manager.setCycling(true)
    var all = Chord.letters.map { CycleBinding(letter: $0, appsOnly: true, order: .recent) }
    try #require(manager.updateCycleBindings(all) == nil)
    #expect(manager.activeBindingCount == 26 && keys.ids.count == 54)
    let original = keys.ids
    let stale = try keys.pair(keys.d)
    let index = try #require(all.firstIndex { $0.letter == "D" })
    all[index] = keys.docs
    try #require(manager.updateCycleBindings(all) == nil)
    for (key, id) in original where key.code != keys.d { #expect(keys.ids[key] == id) }
    for id in stale { manager.dispatchCycle(id) }
    #expect(keys.secondary.isEmpty)
    let fresh = try keys.pair(keys.d)
    manager.dispatchCycle(fresh[1])
    #expect(keys.secondary == [keys.docs] && keys.steps == [-1])
    #expect(manager.bind(.area, Chord(modifier: "⌥", letter: "D")) != nil)
    #expect(manager.bindings.isEmpty)
  }
}
