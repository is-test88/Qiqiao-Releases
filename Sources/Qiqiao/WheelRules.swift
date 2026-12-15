import Foundation

struct WheelProfile: Equatable {
  var vertical = true
  var horizontal = false
  var smoothY = false
  var smoothX = false
  var feel = WheelFeel.standard
  var tuning = WheelTuning()

  var active: Bool { vertical || horizontal || needsOutput }
  var needsOutput: Bool { smoothX || smoothY || tuning.keys[.invert] != .none }
}

enum WheelRule: Equatable {
  case inherit
  case system
  case custom(WheelProfile)

  fileprivate func profile(global: WheelProfile) -> WheelProfile? {
    switch self {
    case .inherit: global
    case .system: nil
    case .custom(let profile): profile
    }
  }
}

struct WheelRules: Equatable {
  var allowlist = false
  private(set) var entries: [String: WheelRule] = [:]

  private static func key(_ id: String) -> String {
    id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  subscript(_ id: String) -> WheelRule {
    get { entries[Self.key(id)] ?? .inherit }
    set {
      let key = Self.key(id)
      guard !key.isEmpty else { return }
      // In an allowlist, explicit inheritance opts this app into global settings.
      entries[key] = newValue
    }
  }

  mutating func remove(_ id: String) {
    entries.removeValue(forKey: Self.key(id))
  }

  func resolve(_ id: String?, global: WheelProfile) -> WheelProfile? {
    if entries.isEmpty { return allowlist ? nil : global }
    guard let id else { return nil }
    let key = Self.key(id)
    guard !key.isEmpty else { return nil }
    guard let rule = entries[key] else { return allowlist ? nil : global }
    return rule.profile(global: global)
  }

  private func anyProfile(global: WheelProfile, matches: (WheelProfile) -> Bool) -> Bool {
    if !allowlist && matches(global) { return true }
    return entries.values.contains { rule in
      guard let profile = rule.profile(global: global) else { return false }
      return matches(profile)
    }
  }

  func hasActive(global: WheelProfile) -> Bool {
    anyProfile(global: global, matches: \.active)
  }

  func needsOutput(global: WheelProfile) -> Bool {
    anyProfile(global: global, matches: \.needsOutput)
  }
}
