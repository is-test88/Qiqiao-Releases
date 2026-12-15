import Foundation

/// Owned by a single catalog or switcher snapshot. Never stores window titles or queries.
final class TargetNameIndex {
  private var spellings: [String: Spelling] = [:]

  private struct Spelling {
    let full: String
    let initials: String

    init(_ name: String) {
      let value = name.applyingTransform(.toLatin, reverse: false)?.folding(
        options: [.caseInsensitive, .diacriticInsensitive],
        locale: Locale(identifier: "en_US_POSIX"))
      let parts = (value ?? "").split(separator: " ")
      full = parts.joined()
      initials = String(parts.compactMap(\.first))
    }
  }

  static func titleMatches(_ title: String, term: String) -> Bool {
    guard !term.isEmpty, term.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }),
      title.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }) else { return false }
    let value = Spelling(String(title.prefix(256)))
    return value.full.contains(term.lowercased()) || value.initials.contains(term.lowercased())
  }

  func reset() { spellings.removeAll() }

  func matches(_ name: String, query: String) -> Bool {
    let value: Spelling
    if let saved = spellings[name] {
      value = saved
    } else {
      value = Spelling(name)
      // Bound retained data even for unusually long labels supplied by other apps.
      if spellings.count < 2048 && name.utf8.count <= 1024 {
        spellings[name] = value
      }
    }
    let term = query.lowercased()
    return value.full.contains(term) || value.initials.contains(term)
  }
}

extension Target {
  func matches(_ query: String, index: TargetNameIndex) -> Bool {
    if query.isEmpty || name.localizedCaseInsensitiveContains(query)
      || detail.localizedCaseInsensitiveContains(query)
      || bundle.localizedCaseInsensitiveContains(query)
    {
      return true
    }
    return query.utf8.allSatisfy { $0 < 128 } && index.matches(name, query: query)
  }
}
