import Foundation

enum DividerBlankAction: String, CaseIterable, Sendable {
  case expand, hold, ignore

  var title: String {
    switch self {
    case .expand: "展开"
    case .hold: "保持展开"
    case .ignore: "不响应"
    }
  }
}

struct DividerPreferences: Equatable, Sendable {
  var blank: DividerBlankAction = .expand
  var hover: DividerHover = .off
  var seconds: Int = 0

  static let key = "bar.divider.preferences.v1"
  static let delays = [0, 3, 5, 10, 30]

  // Opt-in launch behaviour is separate from the strict v1 trigger document.
  static let launchKey = "bar.divider.collapseAtLaunch.v1"

  private struct Document: Codable {
    let version: Int
    let blank: String
    let hover: Int
    let seconds: Int
  }

  private func encoded() -> Data? {
    guard Self.delays.contains(seconds) else { return nil }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try? encoder.encode(
      Document(version: 1, blank: blank.rawValue, hover: hover.rawValue, seconds: seconds))
  }

  static func load(_ defaults: UserDefaults) -> Self {
    guard let data = defaults.object(forKey: key) as? Data, data.count <= 256,
      let document = try? JSONDecoder().decode(Document.self, from: data),
      document.version == 1,
      let blank = DividerBlankAction(rawValue: document.blank),
      let hover = DividerHover(rawValue: document.hover)
    else { return Self() }
    let value = Self(blank: blank, hover: hover, seconds: document.seconds)
    // Also reject duplicate fields, unexpected state and coerced numeric types.
    return value.encoded() == data ? value : Self()
  }

  func save(_ defaults: UserDefaults) {
    guard let data = encoded() else { return }
    defaults.set(data, forKey: Self.key)
  }
}
