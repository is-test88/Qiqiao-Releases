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

  // A single query may combine the application, a title fragment and initials.
  // Transliterate each real title at most once per row and never cache it.
  func cycleMatches(_ row: Target, terms: [String]) -> Bool {
    var title: Spelling?
    for term in terms {
      if row.matches(term, index: self) { continue }
      guard !row.appOnly, row.hasWindowTitle,
        term.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) })
      else { return false }
      if title == nil {
        let prefix = row.detail.prefix(256)
        guard prefix.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) })
        else { return false }
        title = Spelling(String(prefix))
      }
      let key = term.lowercased()
      guard let title, title.full.contains(key) || title.initials.contains(key) else { return false }
    }
    return true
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
