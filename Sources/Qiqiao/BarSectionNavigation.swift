enum BarSectionNavigation {
  static func next(from current: BarSection, available: Set<BarSection>) -> BarSection? {
    // Only opt public groups into automatic navigation. Leaving private items starts at the first.
    let order: [BarSection] = [.ordinary, .always]
    let start = order.firstIndex(of: current).map { $0 + 1 } ?? 0
    for offset in 0..<order.count {
      let candidate = order[(start + offset) % order.count]
      if candidate != current && available.contains(candidate) { return candidate }
    }
    return nil
  }
}

extension Catalog {
  var availableBarSections: Set<BarSection> {
    guard isBar else { return [] }
    return Set(listedBarRows.lazy.map { self.rules.section($0.bundle) })
  }

  // Only look outside the current group on a miss. A private search must never
  // follow the user into a public group where its text could become a recent.
  func publicAlternative(for query: String) -> BarSection? {
    guard isBar, !loading, rules.hasRules, !barStorage.blocksList, section != .privateItems,
      !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    let matches = Set(listedBarRows.compactMap { row -> BarSection? in
      let group = rules.section(row.bundle)
      guard group != .privateItems, group != section, row.matches(query, index: nameIndex) else { return nil }
      return group
    })
    return BarSectionNavigation.next(from: section, available: matches)
  }

  func followBarMatch(_ destination: BarSection, query: String) {
    guard publicAlternative(for: query) == destination, filtered(query).isEmpty else { return }
    section = destination
  }

  @discardableResult
  func cycleBarSection() -> Bool {
    guard let next = BarSectionNavigation.next(from: section, available: availableBarSections)
    else { return false }
    section = next
    return true
  }

  @discardableResult
  func chooseBarSection(_ requested: BarSection) -> Bool {
    guard availableBarSections.contains(requested) else { return false }
    section = requested
    return true
  }
}
