import Foundation

struct MouseButtonRules: Codable, Equatable, Sendable {
  private struct Slot: Hashable, Sendable {
    let app: String?
    let button: Int
  }

  private struct Entry: Codable {
    let app: String?
    let button: Int
    let binding: MouseBinding
  }

  private enum DocumentKey: CodingKey { case version, entries }

  private var documentVersion: Int {
    for case .open in bindings.values { return 2 }
    return 1
  }

  fileprivate enum Failure: LocalizedError {
    case button, app, shortcut, target, limit, damaged, newer, write

    var errorDescription: String? {
      switch self {
      case .button: "请选择中键或其他扩展键，左键和右键始终保留系统操作"
      case .app: "应用标识无效，请重新选择应用"
      case .shortcut: "快捷键无效，请重新选择"
      case .target: "打开目标无效，请重新选择应用、文件或文件夹"
      case .limit: "最多可设 1024 条鼠标按键规则"
      case .damaged: "无法读取鼠标按键规则，已保留原设置"
      case .newer: "鼠标按键规则来自新版七巧，请升级后再试"
      case .write: "未能确认鼠标按键规则已保存，请检查设置"
      }
    }
  }

  static let limit = 1024
  private static let supported = 2...31
  private var bindings: [Slot: MouseBinding] = [:]

  init() {}

  var isEmpty: Bool { bindings.isEmpty }
  var count: Int { bindings.count }
  var apps: [String] { Set(bindings.keys.compactMap(\.app)).sorted() }

  private static func appID(_ id: String) -> String? {
    guard (1...255).contains(id.utf8.count),
      !id.hasPrefix("."), !id.hasSuffix("."), !id.contains(".."),
      id.utf8.allSatisfy({ byte in
        switch byte {
        case 48...57, 65...90, 97...122, 45, 46, 95: true
        default: false
        }
      })
    else { return nil }
    return id.lowercased()
  }

  func buttons(app: String?) -> [Int] {
    let id = app.flatMap(Self.appID)
    guard app == nil || id != nil else { return [] }
    return Self.supported.filter { bindings[Slot(app: id, button: $0)] != nil }
  }

  func binding(_ button: Int, app: String?) -> MouseBinding? {
    let id = app.flatMap(Self.appID)
    guard app == nil || id != nil else { return nil }
    return bindings[Slot(app: id, button: button)]
  }

  mutating func set(_ binding: MouseBinding?, button: Int, app: String?) throws {
    guard Self.supported.contains(button) else { throw Failure.button }
    let id = app.flatMap(Self.appID)
    guard app == nil || id != nil else { throw Failure.app }
    let slot = Slot(app: id, button: button)
    if let binding {
      if case .shortcut(let shortcut) = binding, !shortcut.valid { throw Failure.shortcut }
      if case .open(let target) = binding, !target.valid { throw Failure.target }
      guard count < Self.limit || bindings[slot] != nil else { throw Failure.limit }
    }
    bindings[slot] = binding
  }

  func resolved(_ button: Int, app: String) -> MouseBinding? {
    // Unidentified foreground apps must never accidentally receive a global shortcut.
    guard Self.supported.contains(button), let id = Self.appID(app) else { return nil }
    return bindings[Slot(app: id, button: button)] ?? bindings[Slot(app: nil, button: button)]
  }

  func encode(to encoder: Encoder) throws {
    let entries = bindings.map { Entry(app: $0.key.app, button: $0.key.button, binding: $0.value) }
      .sorted { lhs, rhs in
        if lhs.app == rhs.app { return lhs.button < rhs.button }
        return (lhs.app ?? "") < (rhs.app ?? "")
      }
    var document = encoder.container(keyedBy: DocumentKey.self)
    try document.encode(documentVersion, forKey: .version)
    try document.encode(entries, forKey: .entries)
  }

  init(from decoder: Decoder) throws {
    // Identify future versions before interpreting potentially unknown action types.
    let document = try decoder.container(keyedBy: DocumentKey.self)
    let version = try document.decode(Int.self, forKey: .version)
    guard version <= 2 else { throw Failure.newer }
    guard version >= 1 else { throw Failure.damaged }
    let entries = try document.decode([Entry].self, forKey: .entries)
    guard entries.count <= Self.limit else { throw Failure.damaged }
    self.init()
    for entry in entries {
      guard entry.app == entry.app?.lowercased(), binding(entry.button, app: entry.app) == nil
      else { throw Failure.damaged }
      try set(entry.binding, button: entry.button, app: entry.app)
    }
    guard version == documentVersion else { throw Failure.damaged }
  }
}

@MainActor enum MouseButtonStore {
  static let key = "mouse.button.rules"
  static let maxBytes = 512 * 1024
  private typealias Failure = MouseButtonRules.Failure

  private static func encoded(_ rules: MouseButtonRules) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let bytes = try encoder.encode(rules)
    guard bytes.count <= maxBytes else { throw Failure.write }
    return bytes
  }

  static func load(_ defaults: UserDefaults) throws -> MouseButtonRules {
    guard let raw = defaults.object(forKey: key) else { return MouseButtonRules() }
    guard let bytes = raw as? Data, bytes.count <= maxBytes else { throw Failure.damaged }
    do {
      let rules = try JSONDecoder().decode(MouseButtonRules.self, from: bytes)
      // JSONDecoder ignores duplicate or unknown fields, including inside shortcuts.
      guard try encoded(rules) == bytes else { throw Failure.damaged }
      return rules
    } catch Failure.newer {
      throw Failure.newer
    } catch {
      throw Failure.damaged
    }
  }

  static func save(_ rules: MouseButtonRules, to defaults: UserDefaults) throws {
    _ = try load(defaults)
    guard !rules.isEmpty else { return try clear(defaults) }
    let bytes = try encoded(rules)
    guard try JSONDecoder().decode(MouseButtonRules.self, from: bytes) == rules else {
      throw Failure.write
    }
    defaults.set(bytes, forKey: key)
    guard defaults.object(forKey: key) as? Data == bytes else { throw Failure.write }
  }

  static func clear(_ defaults: UserDefaults) throws {
    defaults.removeObject(forKey: key)
    guard defaults.object(forKey: key) == nil else { throw Failure.write }
  }
}
