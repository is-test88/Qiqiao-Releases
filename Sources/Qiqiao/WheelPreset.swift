import Foundation

struct WheelPreset: Equatable {
  var profile: WheelProfile
  var rules: WheelRules
  var devices: [String: WheelProfile] = [:]
  private static let maxDevices = 32
  static let maxBytes = 1_048_576
  private static let maxEntries = 1024

  func encoded() throws -> Data {
    guard rules.entries.count <= Self.maxEntries, devices.count <= Self.maxDevices else {
      throw CocoaError(.fileWriteUnknown)
    }
    let deviceRows = try devices.map { id, value in
      guard WheelDevice.validKey(id) else { throw CocoaError(.fileWriteUnknown) }
      return Device(id: id, profile: Profile(value))
    }.sorted { $0.id < $1.id }
    let rows = try rules.entries.map { id, rule in
      guard Self.valid(id) else { throw CocoaError(.fileWriteUnknown) }
      switch rule {
      case .inherit: return Entry(id: id, mode: .inherit, profile: nil)
      case .system: return Entry(id: id, mode: .system, profile: nil)
      case .custom(let value): return Entry(id: id, mode: .custom, profile: Profile(value))
      }
    }.sorted { $0.id < $1.id }
    let document = Document(
      version: deviceRows.isEmpty ? 1 : 2, profile: Profile(profile), allowlist: rules.allowlist,
      entries: rows, devices: deviceRows.isEmpty ? nil : deviceRows)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(document)
    guard try Self.decode(data) == self else { throw CocoaError(.fileWriteUnknown) }
    return data
  }

  static func decode(_ data: Data) throws -> Self {
    guard data.count <= maxBytes else { throw CocoaError(.fileReadTooLarge) }
    let document = try JSONDecoder().decode(Document.self, from: data)
    guard document.entries.count <= maxEntries else { throw CocoaError(.fileReadCorruptFile) }
    var devices: [String: WheelProfile] = [:]
    if let rows = document.devices {
      guard document.version == 2, (1...maxDevices).contains(rows.count) else {
        throw CocoaError(.fileReadCorruptFile)
      }
      for row in rows {
        guard WheelDevice.validKey(row.id), devices[row.id] == nil else {
          throw CocoaError(.fileReadCorruptFile)
        }
        devices[row.id] = try row.profile.restore()
      }
    } else if document.version != 1 {
      throw CocoaError(.fileReadCorruptFile)
    }
    var rules = WheelRules()
    rules.allowlist = document.allowlist
    for row in document.entries {
      guard valid(row.id), rules.entries[row.id.lowercased()] == nil else {
        throw CocoaError(.fileReadCorruptFile)
      }
      switch (row.mode, row.profile) {
      case (.inherit, nil): rules[row.id] = .inherit
      case (.system, nil): rules[row.id] = .system
      case (.custom, let value?): rules[row.id] = .custom(try value.restore())
      default: throw CocoaError(.fileReadCorruptFile)
      }
    }
    // JSONDecoder discards duplicate and unknown fields. Neither v1 nor v2
    // permits a colon in a valid key or string, including a device ID.
    let canonical = try JSONEncoder().encode(document)
    guard data.count(where: { $0 == 58 }) == canonical.count(where: { $0 == 58 }) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return Self(profile: try document.profile.restore(), rules: rules, devices: devices)
  }

  private static func valid(_ id: String) -> Bool {
    guard (1...255).contains(id.utf8.count), !id.hasPrefix("."), !id.hasSuffix("."),
      !id.contains("..")
    else { return false }
    return id.utf8.allSatisfy {
      switch $0 {
      case 48...57, 65...90, 97...122, 45, 46, 95: true
      default: false
      }
    }
  }

  private struct Document: Codable {
    let version: Int
    let profile: Profile
    let allowlist: Bool
    let entries: [Entry]
    let devices: [Device]?
  }

  private struct Device: Codable {
    let id: String
    let profile: Profile
  }

  private struct Entry: Codable {
    enum Mode: String, Codable { case inherit, system, custom }
    let id: String
    let mode: Mode
    let profile: Profile?
  }

  // Keep localized display strings and transient runtime state out of the file.
  private struct Profile: Codable {
    enum Feel: String, Codable {
      case gentle, standard, quick
      init(_ value: WheelFeel) {
        switch value {
        case .gentle: self = .gentle
        case .standard: self = .standard
        case .quick: self = .quick
        }
      }
      var value: WheelFeel {
        switch self {
        case .gentle: .gentle
        case .standard: .standard
        case .quick: .quick
        }
      }
    }
    enum Key: String, Codable {
      case none, option, shift, command
      init(_ value: WheelKey) {
        switch value {
        case .none: self = .none
        case .option: self = .option
        case .shift: self = .shift
        case .command: self = .command
        }
      }
      var value: WheelKey {
        switch self {
        case .none: .none
        case .option: .option
        case .shift: .shift
        case .command: .command
        }
      }
    }
    let vertical, horizontal, smoothX, smoothY: Bool
    let feel: Feel
    let minimum, gain, durationPercent: Int
    let accelerate, invert, bypass: Key

    init(_ value: WheelProfile) {
      vertical = value.vertical
      horizontal = value.horizontal
      smoothX = value.smoothX
      smoothY = value.smoothY
      feel = Feel(value.feel)
      minimum = value.tuning.minimum
      gain = value.tuning.gain
      durationPercent = value.tuning.durationPercent
      accelerate = Key(value.tuning.keys[.accelerate])
      invert = Key(value.tuning.keys[.invert])
      bypass = Key(value.tuning.keys[.bypass])
    }

    func restore() throws -> WheelProfile {
      guard (0...64).contains(minimum), (50...250).contains(gain),
        (50...250).contains(durationPercent)
      else { throw CocoaError(.fileReadCorruptFile) }
      var tuning = WheelTuning(minimum: minimum, gain: gain, durationPercent: durationPercent)
      for (action, key) in [
        (WheelAction.accelerate, accelerate), (.invert, invert), (.bypass, bypass),
      ] {
        guard tuning.keys.owner(key.value) == nil else { throw CocoaError(.fileReadCorruptFile) }
        tuning.keys[action] = key.value
      }
      return WheelProfile(
        vertical: vertical, horizontal: horizontal, smoothY: smoothY,
        smoothX: smoothX, feel: feel.value, tuning: tuning)
    }
  }
}
