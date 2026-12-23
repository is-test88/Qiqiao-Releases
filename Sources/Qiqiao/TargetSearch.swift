import Foundation

/// Owned by a single catalog or switcher snapshot. Never stores window titles or queries.
final class TargetNameIndex {
  private var spellings: [String: Spelling] = [:]

  private struct Spelling {
    let full: String
    let initials: String

    static func latin(_ name: String) -> String? {
      name.applyingTransform(.toLatin, reverse: false)?.folding(
        options: [.caseInsensitive, .diacriticInsensitive],
        locale: Locale(identifier: "en_US_POSIX"))
    }

    init(latin value: String?) {
      let parts = (value ?? "").split(separator: " ")
      full = parts.joined()
      initials = String(parts.compactMap(\.first))
    }
  }

  // Only the frozen switcher owns these derived spellings. Keep titles out of
  // the shared app-name cache and discard the spellings when the query clears.
  struct CycleSearch {
    private let apps = TargetNameIndex()
    private var titles: [UUID: Spelling] = [:]

    mutating func clear() { titles.removeAll() }

    mutating func matches(_ row: Target, terms: [String], numbered: inout NumberedPhrases) -> Bool {
      for term in terms {
        if row.matches(term, index: apps) { continue }
        guard !row.appOnly, row.hasWindowTitle,
          term.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) })
        else { return false }
        let title: Spelling
        if let value = titles[row.id] {
          title = value
        } else {
          let prefix = row.detail.prefix(256)
          guard prefix.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) })
          else { return false }
          title = Spelling(latin: numbered.transform(String(prefix), using: Spelling.latin))
          if titles.count < 512 && prefix.utf8.count <= 1024 { titles[row.id] = title }
        }
        let key = term.lowercased()
        guard title.full.contains(key) || title.initials.contains(key) else { return false }
      }
      return true
    }
  }

  func reset() { spellings.removeAll() }

  func matches(_ name: String, query: String) -> Bool {
    let value: Spelling
    if let saved = spellings[name] {
      value = saved
    } else {
      value = Spelling(latin: Spelling.latin(name))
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
