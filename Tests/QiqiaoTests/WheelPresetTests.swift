import Foundation
import Testing

@testable import Qiqiao

private func samplePreset() -> WheelPreset {
  var profile = WheelProfile(vertical: false, horizontal: true, smoothY: true, feel: .gentle)
  profile.tuning = WheelTuning(minimum: 64, gain: 50, durationPercent: 250)
  profile.tuning.keys[.accelerate] = .shift
  profile.tuning.keys[.invert] = .option
  profile.tuning.keys[.bypass] = .command
  var rules = WheelRules()
  rules.allowlist = true
  rules["com.apple.Finder"] = .inherit
  rules["net.example.code-editor"] = .system
  rules["app.reader_2"] = .custom(
    WheelProfile(smoothX: true, feel: .quick, tuning: WheelTuning(gain: 250, durationPercent: 50)))
  return WheelPreset(profile: profile, rules: rules)
}

@Test func wheelPresetReplaysAllRulesAndBindingsDeterministically() throws {
  let sample = samplePreset()
  let bytes = try sample.encoded()
  let restored = try WheelPreset.decode(bytes)
  #expect(restored == sample)
  #expect(restored.rules.entries["com.apple.finder"] == .inherit)
  #expect(restored.rules.resolve(nil, global: restored.profile) == nil)
  var reordered = WheelRules()
  reordered.allowlist = true
  for id in sample.rules.entries.keys.sorted(by: >) { reordered[id] = sample.rules[id] }
  #expect(try WheelPreset(profile: sample.profile, rules: reordered).encoded() == bytes)
  let text = String(decoding: bytes, as: UTF8.self)
  #expect(text.utf8.allSatisfy { $0 < 128 })
  for field in ["name", "path", "enabled", "active", "running"] {
    #expect(!text.contains("\"\(field)\""))
  }
  let empty = WheelPreset(profile: WheelProfile(), rules: WheelRules())
  #expect(try WheelPreset.decode(empty.encoded()) == empty)
}

@Test func wheelPresetRejectsAmbiguousOrInvalidDocumentsAsAWhole() throws {
  let json = String(decoding: try samplePreset().encoded(), as: UTF8.self)
  for (old, replacement) in [
    (#""version":1"#, #""version":2"#),
    (#""version":1"#, #""version":1,"version":1"#),
    (#""version":1"#, #""version":1,"enabled":true"#),
    (#""allowlist":true"#, #""allowlist":1"#),
    ("net.example.code-editor", "COM.APPLE.FINDER"),
    ("net.example.code-editor", "file:///private/demo"),
    ("net.example.code-editor", "bad..id"),
    (#""mode":"custom""#, #""mode":"inherit""#),
    (#""mode":"system""#, #""mode":"custom""#),
    (#""gain":250"#, #""gain":251"#),
    (#""minimum":64"#, #""minimum":-1"#),
    (#""durationPercent":50"#, #""durationPercent":49"#),
    (#""invert":"option""#, #""invert":"shift""#),
    (#""bypass":"command""#, #""bypass":"control""#),
    (#""feel":"quick""#, #""feel":"跟手""#),
  ] {
    let changed = json.replacingOccurrences(of: old, with: replacement)
    #expect(changed != json)
    #expect(throws: (any Error).self) { _ = try WheelPreset.decode(Data(changed.utf8)) }
  }
  var oversized = Data(json.utf8)
  oversized.append(Data(repeating: 32, count: WheelPreset.maxBytes + 1 - oversized.count))
  #expect(throws: (any Error).self) { _ = try WheelPreset.decode(oversized) }
}

@Test func wheelPresetRefusesInvalidWritesAndExcessRules() throws {
  for id in ["/tmp/file", "one two", ".abc", "com.", "a..b", String(repeating: "z", count: 256)] {
    var value = samplePreset()
    value.rules[id] = .system
    #expect(throws: (any Error).self) { _ = try value.encoded() }
  }
  for tuning in [
    WheelTuning(minimum: 65), WheelTuning(gain: 49), WheelTuning(durationPercent: 251),
  ] {
    var value = samplePreset()
    value.profile.tuning = tuning
    #expect(throws: (any Error).self) { _ = try value.encoded() }
    value = samplePreset()
    value.rules["com.example"] = .custom(WheelProfile(tuning: tuning))
    #expect(throws: (any Error).self) { _ = try value.encoded() }
  }
  var many = WheelPreset(profile: WheelProfile(), rules: WheelRules())
  for index in 0..<1024 { many.rules["org.demo.\(index)"] = .inherit }
  #expect(try WheelPreset.decode(many.encoded()) == many)
  many.rules["org.demo.extra"] = .system
  #expect(throws: (any Error).self) { _ = try many.encoded() }
}
