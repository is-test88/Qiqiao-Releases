import Foundation

/// Session-only shortcuts to applications. Never retain a process, AX target or icon label.
struct BarRecents: Equatable {
  private var bundles: [String] = []
  private(set) var lastQuery = ""
  private(set) var queryBundle: String?
  private(set) var querySection: BarSection = .always
  var isEmpty: Bool { bundles.isEmpty }

  private static func key(_ row: Target) -> String? {
    guard row.systemSymbol == nil, row.pid > 0 else { return nil }
    let id = row.bundle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !id.isEmpty else { return nil }
    return id.lowercased()
  }

  mutating func record(_ row: Target, query: String, section: BarSection = .always) {
    guard section != .privateItems else { return }
    guard let id = Self.key(row) else { return }
    bundles.removeAll { $0 == id }
    bundles.insert(id, at: 0)
    // A search must not retain a seventh application when its owner ages out.
    if bundles.count > 6 {
      let evicted = bundles.removeLast()
      if queryBundle == evicted { queryBundle = nil }
    }

    var text = ""
    for character in query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(128) {
      guard text.utf8.count + character.utf8.count <= 512 else { break }
      text.append(character)
    }
    if !text.isEmpty {
      lastQuery = text
      queryBundle = id
      querySection = section
    }
  }

  mutating func clear() {
    self = Self()
  }

  /// Use only to open the application. The first online row supplies the current
  /// identity required by Desktop.open, never a remembered choice of status icon.
  func recent(in rows: [Target]) -> [Target] {
    guard !isEmpty else { return [] }
    var pending = Set(bundles)
    var current: [String: Target] = [:]
    for row in rows {
      guard let id = Self.key(row), pending.remove(id) != nil else { continue }
      current[id] = row
      if pending.isEmpty { break }
    }
    return bundles.compactMap { current[$0] }
  }
}
