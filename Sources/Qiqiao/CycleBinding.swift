import Foundation

struct CycleBinding: Equatable, Sendable {
  var letter: String
  var appsOnly: Bool
  var order: CycleOrder

  static let key = "windowCycle.bindings.v1"

  enum Failure: LocalizedError {
    case invalid, damaged, newer, write

    var errorDescription: String? {
      switch self {
      case .invalid: "请使用 A–Z 中的单个大写字母，每个字母只能绑定一次"
      case .damaged: "无法读取窗口切换按键设置，已保留原数据"
      case .newer: "窗口切换按键设置来自新版七巧，请升级后再试"
      case .write: "请检查窗口切换快捷键是否已保存"
      }
    }
  }

  private struct Document: Codable {
    struct Entry: Codable {
      let letter: String
      let appsOnly: Bool
      let order: String
    }

    let version: Int
    let bindings: [Entry]
  }

  private static func encoded(_ bindings: [Self]) throws -> Data {
    guard bindings.count <= 26 else { throw Failure.invalid }
    var seen = Set<String>()
    let entries = try bindings.map { binding in
      let letter = binding.letter
      guard letter.utf8.count == 1, let byte = letter.utf8.first,
        (65...90).contains(byte), seen.insert(letter).inserted
      else { throw Failure.invalid }
      return Document.Entry(letter: letter, appsOnly: binding.appsOnly, order: binding.order.rawValue)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(Document(version: 1, bindings: entries))
  }

  static func load(_ defaults: UserDefaults) throws -> [Self] {
    guard let value = defaults.object(forKey: key) else { return [] }
    guard let data = value as? Data, data.count <= 16 * 1024,
      let document = try? JSONDecoder().decode(Document.self, from: data)
    else { throw Failure.damaged }
    guard document.version <= 1 else { throw Failure.newer }
    guard document.version == 1 else { throw Failure.damaged }
    let bindings = try document.bindings.map { entry in
      guard let order = CycleOrder(rawValue: entry.order) else { throw Failure.damaged }
      return Self(letter: entry.letter, appsOnly: entry.appsOnly, order: order)
    }
    // Reject unknown or duplicate fields instead of silently discarding them on the next edit.
    guard (try? encoded(bindings)) == data else { throw Failure.damaged }
    return bindings
  }

  static func save(_ bindings: [Self], to defaults: UserDefaults) throws {
    let data = try encoded(bindings)
    _ = try load(defaults)
    defaults.set(data, forKey: key)
    guard defaults.object(forKey: key) as? Data == data else { throw Failure.write }
  }

  static func reset(_ defaults: UserDefaults) {
    defaults.removeObject(forKey: key)
  }
}
