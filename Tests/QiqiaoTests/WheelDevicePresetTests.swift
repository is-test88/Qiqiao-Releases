import Foundation
import Testing

@testable import Qiqiao

struct WheelDevicePresetTests {
  private func example() -> WheelPreset {
    var rules = WheelRules()
    rules.allowlist = true
    rules["com.example.app"] = .inherit
    rules["com.example.other"] = .system
    var mouse = WheelProfile(vertical: false, horizontal: true, smoothX: true, feel: .quick)
    mouse.tuning = WheelTuning(minimum: 32, gain: 175, durationPercent: 125)
    mouse.tuning.keys[.accelerate] = .option
    mouse.tuning.keys[.invert] = .shift
    mouse.tuning.keys[.bypass] = .command
    return WheelPreset(profile: WheelProfile(), rules: rules, devices: [
      "usb-046d-c52b": mouse,
      "bluetooth-046d-c52b": WheelProfile(smoothY: true, feel: .gentle),
      "ble-046d-c52b": WheelProfile(vertical: false),
    ])
  }

  @Test func noDevicesPreservesLegacyBytes() throws {
    let json = #"{"allowlist":false,"entries":[],"profile":{"accelerate":"none","bypass":"none","durationPercent":100,"feel":"standard","gain":100,"horizontal":false,"invert":"none","minimum":0,"smoothX":false,"smoothY":false,"vertical":true},"version":1}"#
    let bytes = Data(json.utf8)
    var preset = try WheelPreset.decode(bytes)
    #expect(preset.devices.isEmpty)
    #expect(try preset.encoded() == bytes)
    preset.devices = example().devices
    #expect(try WheelPreset.decode(preset.encoded()) == preset)
    preset.devices.removeAll()
    #expect(try preset.encoded() == bytes)
    for replacement in [#""version":1,"devices":null"#, #""version":1,"devices":[]"#,
                        #""version":2"#, #""version":2,"devices":[]"#] {
      let bad = json.replacingOccurrences(of: #""version":1"#, with: replacement)
      #expect(throws: (any Error).self) { _ = try WheelPreset.decode(Data(bad.utf8)) }
    }
  }

  @Test func rejectsDuplicateDeviceFieldsAndInvalidSettings() throws {
    let sample = example()
    let bytes = try sample.encoded()
    let json = String(decoding: bytes, as: UTF8.self)
    #expect(try WheelPreset.decode(bytes) == sample)
    var reversed = sample
    reversed.devices = [:]
    for key in sample.devices.keys.sorted(by: >) { reversed.devices[key] = sample.devices[key] }
    #expect(try reversed.encoded() == bytes)
    for (from, to) in [
      (#""version":2"#, #""version":1"#),
      (#""version":2"#, #""version":3"#),
      (#""devices":["#, #""devices":[],"devices":["#),
      ("usb-046d-c52b", "ble-046d-c52b"),
      ("usb-046d-c52b", "usb-0000-c52b"),
      ("usb-046d-c52b", "usb-046D-c52b"),
      (#""id":"usb-046d-c52b""#, #""id":"usb-046d-c52b","id":"usb-046d-c52b""#),
      (#""gain":175"#, #""gain":175,"enabled":true"#),
      (#""gain":175"#, #""gain":251"#),
      (#""invert":"shift""#, #""invert":"option""#),
    ] {
      let bad = json.replacingOccurrences(of: from, with: to)
      #expect(bad != json)
      #expect(throws: (any Error).self) { _ = try WheelPreset.decode(Data(bad.utf8)) }
    }
    var invalid = sample
    invalid.devices["/private/unknown"] = WheelProfile()
    #expect(throws: (any Error).self) { _ = try invalid.encoded() }
    invalid = sample
    invalid.devices["usb-046d-c52b"]?.tuning.minimum = -1
    #expect(throws: (any Error).self) { _ = try invalid.encoded() }
  }

  @Test func limitAppliesToReadAndWrite() throws {
    var preset = example()
    preset.devices.removeAll()
    for index in 1...32 {
      preset.devices[String(format: "usb-046d-%04x", index)] = WheelProfile()
    }
    let valid = try preset.encoded()
    #expect(try WheelPreset.decode(valid) == preset)
    let extra = "usb-046d-ffff"
    preset.devices[extra] = WheelProfile()
    #expect(throws: (any Error).self) { _ = try preset.encoded() }
    var object = try #require(JSONSerialization.jsonObject(with: valid) as? [String: Any])
    var rows = try #require(object["devices"] as? [[String: Any]])
    var added = try #require(rows.first)
    added["id"] = extra
    rows.append(added)
    object["devices"] = rows
    let invalid = try JSONSerialization.data(withJSONObject: object)
    #expect(throws: (any Error).self) { _ = try WheelPreset.decode(invalid) }
  }

  @MainActor @Test func restoresDevicesWithoutStartingInput() throws {
    let name = "test.wheel.device." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let preset = example()
    try WheelPresetStore(defaults: defaults).save(preset)
    let wheel = Wheel()
    wheel.loadPreferences(defaults)
    #expect(wheel.currentPreset == preset)
    #expect(!wheel.enabled && !wheel.buttons.enabled && wheel.trial.remaining == 0)
    wheel.resetPreferences()
    #expect(wheel.currentPreset.devices.isEmpty)
    #expect(defaults.object(forKey: WheelPresetStore.key) == nil)
  }
}
