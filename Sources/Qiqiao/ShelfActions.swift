import Foundation
import Observation

enum ShelfAction: String, CaseIterable, Identifiable, Sendable, Codable {
  case copy, paths, reveal, duplicate, zip, preview

  var id: String { rawValue }

  var title: String {
    switch self {
    case .copy: "复制文件"
    case .paths: "复制路径"
    case .reveal: "访达显示"
    case .duplicate: "复制到…"
    case .zip: "压缩 ZIP…"
    case .preview: "快速查看"
    }
  }

  var symbol: String {
    switch self {
    case .copy: "doc.on.doc"
    case .paths: "link"
    case .reveal: "folder"
    case .duplicate: "folder.badge.plus"
    case .zip: "doc.zipper"
    case .preview: "eye"
    }
  }
}

@MainActor @Observable final class ShelfActions {
  static let key = "shelf.actions"
  nonisolated static let symbols =
    ShelfAction.allCases.map(\.symbol) + [
      "doc", "paperclip", "archivebox", "tray", "magnifyingglass", "star",
    ]

  // Store stable IDs, never display labels or menu offsets. Unknown IDs belong
  // to another release and must survive edits by this one.
  private struct Document: Codable, Equatable {
    var version = 1
    var ordered = ShelfAction.allCases.map(\.id)
    var favorites = [ShelfAction.paths.id, ShelfAction.duplicate.id, ShelfAction.zip.id]
    var symbols: [String: String] = [:]

    mutating func prepare() -> Bool {
      let ids = Set(ordered)
      guard version == 1, ordered.count <= 128, ids.count == ordered.count,
        ordered.allSatisfy(Self.validID), Set(favorites).count == favorites.count,
        ids.isSuperset(of: favorites), ids.isSuperset(of: symbols.keys),
        symbols.allSatisfy({ key, value in
          ShelfAction(rawValue: key) == nil
            ? Self.validID(value) : ShelfActions.symbols.contains(value)
        })
      else { return false }
      ordered += ShelfAction.allCases.map(\.id).filter { !ids.contains($0) }
      return ordered.count <= 128
    }

    private static func validID(_ id: String) -> Bool {
      (1...128).contains(id.utf8.count)
        && id.utf8.allSatisfy {
          switch $0 {
          case 48...57, 65...90, 97...122, 45, 46, 95: true
          default: false
          }
        }
    }
  }

  private let defaults: UserDefaults
  private var document = Document()
  private(set) var damaged = false
  private(set) var ordered = ShelfAction.allCases

  var favorites: [ShelfAction] {
    guard !damaged else { return [] }
    // Unknown favorites do not occupy a visible slot. If a later release
    // recognizes them, it still displays at most six in menu order.
    return Array(ordered.filter { document.favorites.contains($0.id) }.prefix(6))
  }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    reload()
  }

  private func reload() {
    var value = Document()
    if let raw = defaults.object(forKey: Self.key) {
      guard let bytes = raw as? Data, bytes.count <= 64 * 1024,
        var decoded = try? JSONDecoder().decode(Document.self, from: bytes),
        decoded.prepare(),
        // V1 IDs contain no colons. Additional separators indicate unknown
        // or duplicate fields that JSONDecoder would silently discard.
        bytes.count(where: { $0 == 58 }) == 4 + decoded.symbols.count
      else {
        damaged = true
        return
      }
      value = decoded
    }
    document = value
    ordered = value.ordered.compactMap(ShelfAction.init(rawValue:))
    damaged = false
  }

  private func edit(_ change: (inout Document) -> Void) {
    guard !damaged else { return }
    // Recheck before writing so an already open panel cannot overwrite a
    // damaged or newer document installed after the panel was opened.
    reload()
    guard !damaged else { return }
    var next = document
    change(&next)
    guard next != document, let data = try? JSONEncoder().encode(next), data.count <= 64 * 1024
    else { return }
    defaults.set(data, forKey: Self.key)
    reload()
  }

  func toggle(_ action: ShelfAction) {
    edit { value in
      if favorites.contains(action) {
        value.favorites.removeAll { $0 == action.id }
      } else if favorites.count < 6 {
        value.favorites.append(action.id)
      }
    }
  }

  func replace(_ old: ShelfAction, with action: ShelfAction) {
    edit { value in
      guard favorites.contains(old), !favorites.contains(action),
        let index = value.favorites.firstIndex(of: old.id) else { return }
      value.favorites[index] = action.id
    }
  }

  func move(_ action: ShelfAction, by delta: Int) {
    edit { value in
      var visible = ordered
      guard let index = visible.firstIndex(of: action) else { return }
      let destination = index + min(visible.count - 1 - index, max(-index, delta))
      guard destination != index else { return }
      visible.remove(at: index)
      visible.insert(action, at: destination)
      var replacements = visible.makeIterator()
      value.ordered = value.ordered.map { id in
        guard ShelfAction(rawValue: id) != nil else { return id }
        return replacements.next()?.id ?? id
      }
    }
  }

  func symbol(_ action: ShelfAction) -> String {
    document.symbols[action.id] ?? action.symbol
  }

  func setSymbol(_ symbol: String, for action: ShelfAction) {
    guard Self.symbols.contains(symbol) else { return }
    edit { value in
      value.symbols[action.id] = symbol == action.symbol ? nil : symbol
    }
  }

  func reset() {
    defaults.removeObject(forKey: Self.key)
    reload()
  }
}
