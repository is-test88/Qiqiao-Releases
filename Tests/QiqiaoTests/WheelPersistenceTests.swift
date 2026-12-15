import Foundation
import Testing
@testable import Qiqiao

@MainActor @Test func wheelSavingDoesNotArmInputOrPersistPreviewChanges() throws {
  let suite = "test.qiqiao.wheel." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let wheel = Wheel()
  wheel.loadPreferences(defaults)
  wheel.rules["local.sample"] = .system
  wheel.tuning.minimum = 8
  wheel.trial.begin { Issue.record("retained trial unexpectedly expired") }
  wheel.savePreferences()
  #expect(defaults.object(forKey: WheelPresetStore.key) == nil)
  wheel.trial.keep()
  #expect(defaults.object(forKey: WheelPresetStore.key) == nil)
  wheel.savePreferences()
  let saved = try #require(wheel.savedPreset)
  wheel.rules.remove("local.sample")
  wheel.tuning.minimum = 12
  #expect(wheel.changedPreset)
  let relaunched = Wheel()
  relaunched.loadPreferences(defaults)
  #expect(relaunched.currentPreset == saved)
  #expect(!relaunched.enabled && relaunched.trial.remaining == 0)
  wheel.restorePreferences()
  #expect(wheel.currentPreset == relaunched.currentPreset)
  #expect(!wheel.changedPreset)
  wheel.resetPreferences()
  let reset = Wheel()
  reset.loadPreferences(defaults)
  #expect(wheel.currentPreset == reset.currentPreset)
  #expect(reset.tuning.keys[.accelerate] == .option)
  #expect(reset.tuning.keys[.invert] == .shift)
  #expect(reset.tuning.keys[.bypass] == .command)
  #expect(wheel.savedPreset == nil && !wheel.changedPreset)
  #expect(defaults.object(forKey: WheelPresetStore.key) == nil)
}

@MainActor @Test func wheelDamageBlocksNewTapAndPreservesSavedBytes() throws {
  let suite = "test.qiqiao.wheel." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let wheel = Wheel()
  let bad = Data("unknown".utf8)
  wheel.loadPreferences(defaults)
  wheel.savePreferences()
  defaults.set(bad, forKey: WheelPresetStore.key)
  wheel.vertical = false
  wheel.savePreferences()
  #expect(wheel.damagedPreset && !wheel.enabled)
  #expect(defaults.data(forKey: WheelPresetStore.key) == bad)
  let fresh = Wheel()
  fresh.loadPreferences(defaults)
  try #require(fresh.damagedPreset)
  #expect(fresh.savedPreset == nil && !fresh.enabled)
  fresh.savePreferences()
  #expect(defaults.data(forKey: WheelPresetStore.key) == bad)
  fresh.resetPreferences()
  #expect(!fresh.damagedPreset)
  fresh.savePreferences()
  #expect(fresh.savedPreset == fresh.currentPreset)
}

@MainActor @Test func wheelDefaultsOnAndRemembersOptOutAcrossAutomaticSaves() throws {
  let suite = "test.qiqiao.wheel." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let wheel = Wheel()
  wheel.loadPreferences(defaults, autosave: true)
  #expect(wheel.resumeOnLaunch && !wheel.changedPreset)
  #expect(!wheel.enabled && defaults.object(forKey: WheelPresetStore.key) == nil)
  wheel.smoothY = true
  wheel.rules["local.sample"] = .system
  wheel.disableEnhancement()
  wheel.horizontal = true
  let saved = try #require(defaults.data(forKey: WheelPresetStore.key))
  wheel.trial.begin { }
  wheel.vertical = false
  wheel.trial.cancel()
  #expect(defaults.data(forKey: WheelPresetStore.key) == saved)
  let next = Wheel()
  next.loadPreferences(defaults, autosave: true)
  #expect(!next.resumeOnLaunch && !next.enabled)
  #expect(next.vertical && next.horizontal && next.smoothY)
  #expect(next.rules == wheel.rules)
  next.resetPreferences()
  #expect(defaults.object(forKey: WheelPresetStore.key) == nil)
  #expect(!next.resumeOnLaunch)
}

@MainActor @Test func wheelAutomaticSavePreservesUnreadablePreset() throws {
  let suite = "test.qiqiao.wheel." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let wheel = Wheel()
  wheel.loadPreferences(defaults, autosave: true)
  let unknown = Data("future-wheel".utf8)
  defaults.set(unknown, forKey: WheelPresetStore.key)
  wheel.smoothX = true
  #expect(wheel.damagedPreset && !wheel.enabled)
  #expect(defaults.data(forKey: WheelPresetStore.key) == unknown)
}
