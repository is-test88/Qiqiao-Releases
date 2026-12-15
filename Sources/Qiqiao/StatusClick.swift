import Foundation

enum StatusClick: String, CaseIterable, Sendable {
  case panel, menu, divider, wake, area, windows, mouse, paste, shelf

  var title: String {
    switch self {
    case .panel: "显示或隐藏主窗口"
    case .menu: "打开快捷菜单"
    case .divider: "收展菜单栏图标"
    case .wake: "开关保持唤醒"
    case .area: "区域截图"
    case .windows: "多窗口截图"
    case .mouse: "鼠标增强"
    case .paste: "剪贴板"
    case .shelf: "暂存架"
    }
  }

  static let key = "status.click.v1"
  private static let legacyKey = "power.click.v1"

  static func load(_ defaults: UserDefaults) -> Self {
    // A newer version's action must not silently enable the legacy power shortcut.
    if let value = defaults.object(forKey: key) {
      guard let raw = value as? String else { return .panel }
      return Self(rawValue: raw) ?? .panel
    }
    if defaults.object(forKey: legacyKey) == nil { return .divider }
    guard let flag = defaults.object(forKey: legacyKey) as? NSNumber,
      CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue
    else { return .panel }
    return .wake
  }

  func save(_ defaults: UserDefaults) {
    defaults.set(rawValue, forKey: Self.key)
    // UserDefaults can treat 1 and true as equal and leave a corrupt numeric value intact.
    if let old = defaults.object(forKey: Self.legacyKey) as? NSNumber,
      CFGetTypeID(old) != CFBooleanGetTypeID()
    {
      defaults.removeObject(forKey: Self.legacyKey)
    }
    defaults.set(self == .wake, forKey: Self.legacyKey)
  }

  // The menu bar owns the click preference. Inline and strip share the divider action.
  var menuBarChoice: Self { self == .menu ? .menu : .divider }
}
