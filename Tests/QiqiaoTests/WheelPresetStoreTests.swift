import Foundation
import Testing

@testable import Qiqiao

private final class TrialPresetDefaults: UserDefaults {
  var readOnly = false

  override func set(_ value: Any?, forKey defaultName: String) {
    if !readOnly { super.set(value, forKey: defaultName) }
  }

  override func removeObject(forKey defaultName: String) {
    if !readOnly { super.removeObject(forKey: defaultName) }
  }
}

@MainActor private func withWheelDefaults(
  _ run: (TrialPresetDefaults, WheelPresetStore, WheelPreset) throws -> Void
) throws {
  let name = "qiqiao.tests.wheel.preset." + UUID().uuidString
  let defaults = try #require(TrialPresetDefaults(suiteName: name))
  defer {
    defaults.readOnly = false
    defaults.removePersistentDomain(forName: name)
  }
  var rules = WheelRules()
  rules["org.example.editor"] = .system
  let preset = WheelPreset(profile: WheelProfile(), rules: rules)
  try run(defaults, WheelPresetStore(defaults: defaults), preset)
}

@Test @MainActor func wheelPresetStoreRoundTripsAndClearsOnlyItsKey() throws {
  try withWheelDefaults { defaults, store, preset in
    defaults.set("keep", forKey: "other")
    #expect(try store.read() == nil)
    try store.save(preset)
    let second = WheelPresetStore(defaults: defaults)
    #expect(try second.read() == preset)
    var changed = preset
    changed.profile.horizontal.toggle()
    try second.save(changed)
    #expect(try store.read() == changed)
    try store.clear()
    try store.clear()
    #expect(try second.read() == nil)
    #expect(defaults.string(forKey: "other") == "keep")
  }
}

@Test @MainActor func wheelPresetStoreRejectsWrongTypesEvenWithoutPriorRead() throws {
  try withWheelDefaults { defaults, store, preset in
    let key = WheelPresetStore.key
    for value: NSObject in [NSNumber(value: true), "value" as NSString, ["a"] as NSArray] {
      defaults.set(value, forKey: key)
      #expect(throws: (any Error).self) { try store.save(preset) }
      #expect(throws: (any Error).self) { try store.read() }
      #expect((defaults.object(forKey: key) as? NSObject) == value)
      try store.clear()
      #expect(try store.read() == nil)
    }
  }
}

@Test @MainActor func wheelPresetStorePreservesUnreadableBytesUntilExplicitClear() throws {
  try withWheelDefaults { defaults, store, preset in
    var future = try #require(
      JSONSerialization.jsonObject(with: preset.encoded()) as? [String: Any])
    future["version"] = 999
    let key = WheelPresetStore.key
    for bytes in [Data(), Data([0xff, 0xf0]), try JSONSerialization.data(withJSONObject: future)] {
      try store.save(preset)
      defaults.set(bytes, forKey: key)
      #expect(throws: (any Error).self) { try store.save(preset) }
      #expect(throws: (any Error).self) { try store.read() }
      #expect(defaults.data(forKey: key) == bytes)
      try store.clear()
    }
    try store.save(preset)
    #expect(try store.read() == preset)
  }
}

@Test @MainActor func wheelPresetStoreInvalidInputAndDeniedWritesPreserveOldValue() throws {
  try withWheelDefaults { defaults, store, preset in
    try store.save(preset)
    let original = try #require(defaults.data(forKey: WheelPresetStore.key))
    var invalid = preset
    invalid.profile.tuning.gain = 999
    #expect(throws: (any Error).self) { try store.save(invalid) }
    #expect(defaults.data(forKey: WheelPresetStore.key) == original)
    defaults.readOnly = true
    var changed = preset
    changed.profile.horizontal.toggle()
    #expect(throws: (any Error).self) { try store.save(changed) }
    #expect(throws: (any Error).self) { try store.clear() }
    #expect(try store.read() == preset)
    #expect(defaults.data(forKey: WheelPresetStore.key) == original)
  }
}
