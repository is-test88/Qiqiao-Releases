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

// Keep one in-memory decision, never event data, application IDs or window titles.
enum WheelFeedback: Equatable {
  enum Origin: String {
    case global = "全局设置"
    case device = "设备规则"
    case app = "应用规则"
  }
  enum Bypass: String {
    case unknownDevice = "未匹配到设备"
    case unknownApp = "未识别前台应用"
    case excluded = "应用不在启用列表"
    case system = "应用规则"
    case modifier = "组合键或临时跳过"
    case switched = "滚动目标已变化"
  }
  case bypass(Bypass)
  case routed(Origin, reversed: Bool, smoothed: Bool)

  var message: String {
    switch self {
    case .bypass(let reason):
      return reason.rawValue + " · 使用系统滚动"
    case .routed(let origin, let reversed, let smoothed):
      let effect = switch (reversed, smoothed) {
      case (true, true): "反向并平滑"
      case (true, false): "仅反向"
      case (false, true): "仅平滑"
      case (false, false): "使用系统滚动"
      }
      return origin.rawValue + " · " + effect
    }
  }
}
