import Foundation

struct CycleRule: Codable, Equatable, Identifiable, Sendable {
  let id: UUID
  var bundle: String
  var name: String
  var title: String
  var pause: Bool

  init(id: UUID = UUID(), bundle: String, name: String, title: String = "", pause: Bool = false) {
    self.id = id
    self.bundle = bundle
    self.name = name
    self.title = title
    self.pause = pause
  }
}

struct CycleRules: Equatable, Sendable {
  static let key = "windowCycle.rules"
  private static let comparison: String.CompareOptions = [.caseInsensitive, .widthInsensitive]
  private(set) var items: [CycleRule] = []

  init() {}

  private enum Failure: LocalizedError {
    case limit, invalidBundle, invalidText, missingScope, duplicate, damaged, newer, write

    var errorDescription: String? {
      switch self {
      case .limit: "最多保存 64 条规则，请先移除不需要的规则"
      case .invalidBundle: "应用标识无效，请重新选择应用"
      case .invalidText: "应用名最多 128 字，标题关键词最多 256 字，不能含首尾空白或控制字符"
      case .missingScope: "请选择应用或填写标题关键词。暂停快捷键时只能指定应用"
      case .duplicate: "这条规则已存在"
      case .damaged: "窗口切换规则无法读取，已保留原数据"
      case .newer: "窗口切换规则由更高版本保存，请升级七巧后再试"
      case .write: "未能确认窗口切换规则已保存，请重试"
      }
    }
  }

  private struct Document: Codable {
    let version: Int
    let items: [CycleRule]
  }

  private func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(Document(version: 1, items: items))
  }

  static func load(_ defaults: UserDefaults = .standard) throws -> Self {
    guard let raw = defaults.object(forKey: key) else { return Self() }
    guard let data = raw as? Data, data.count <= 256 * 1024,
      let document = try? JSONDecoder().decode(Document.self, from: data)
    else { throw Failure.damaged }
    guard document.version <= 1 else { throw Failure.newer }
    guard document.version == 1, document.items.count <= 64 else { throw Failure.damaged }
    var result = Self()
    do {
      for item in document.items { try result.add(item) }
      // Only accept the exact format written here. JSONDecoder alone ignores
      // extra and duplicate keys, which could silently change a rule's scope.
      guard try result.encoded() == data else { throw Failure.damaged }
    } catch { throw Failure.damaged }
    return result
  }

  func save(_ defaults: UserDefaults = .standard) throws {
    // A stale editor must not overwrite a damaged or newer document.
    _ = try Self.load(defaults)
    guard let data = try? encoded(), data.count <= 256 * 1024 else { throw Failure.write }
    defaults.set(data, forKey: Self.key)
    guard defaults.object(forKey: Self.key) as? Data == data else { throw Failure.write }
  }

  static func reset(_ defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: key)
  }

  private static func validBundle(_ id: String) -> Bool {
    guard id.utf8.count <= 255, !id.hasPrefix("."), !id.hasSuffix("."), !id.contains("..") else {
      return false
    }
    return id.utf8.allSatisfy {
      switch $0 {
      case 48...57, 65...90, 97...122, 45, 46, 95: true
      default: false
      }
    }
  }

  private static func validText(_ value: String, limit: Int) -> Bool {
    value.utf8.count <= limit * 8 && value.count <= limit
      && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
      && value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
  }

  mutating func add(_ rule: CycleRule) throws {
    guard items.count < 64 else { throw Failure.limit }
    guard Self.validBundle(rule.bundle) else { throw Failure.invalidBundle }
    guard Self.validText(rule.name, limit: 128), Self.validText(rule.title, limit: 256) else {
      throw Failure.invalidText
    }
    guard rule.bundle.isEmpty ? !rule.title.isEmpty : !rule.name.isEmpty,
      !rule.pause || (!rule.bundle.isEmpty && rule.title.isEmpty)
    else { throw Failure.missingScope }
    guard
      !items.contains(where: {
        $0.id == rule.id
          || ($0.pause == rule.pause
            && $0.bundle.caseInsensitiveCompare(rule.bundle) == .orderedSame
            && $0.title.compare(rule.title, options: Self.comparison) == .orderedSame)
      })
    else { throw Failure.duplicate }
    items.append(rule)
  }

  mutating func remove(_ id: UUID) {
    items.removeAll { $0.id == id }
  }

  func pauses(_ bundle: String?) -> Bool {
    guard let bundle, !bundle.isEmpty else { return false }
    return items.contains { $0.pause && $0.bundle.caseInsensitiveCompare(bundle) == .orderedSame }
  }
}

extension CycleRules {
  func allows(_ target: Target) -> Bool {
    !items.contains { rule in
      guard !rule.pause,
        rule.bundle.isEmpty || rule.bundle.caseInsensitiveCompare(target.bundle) == .orderedSame
      else { return false }
      if rule.title.isEmpty { return true }
      guard !target.appOnly, target.hasWindowTitle else { return false }
      return target.detail.range(of: rule.title, options: Self.comparison) != nil
    }
  }
}
