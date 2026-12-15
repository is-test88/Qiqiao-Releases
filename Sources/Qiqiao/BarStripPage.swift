import Foundation

struct BarStripPage: Sendable {
  let items: [Target]
  let section: BarSection
  let page: Int
  let pages: Int
  let sections: [BarSection]

  init(rows: [Target], rules: BarRules, section: BarSection, page: Int, capacity: Int, collapsedOnly: Bool = false) {
    // A running application is a fallback only when we have no confirmed icon.
    // Suppress the fallback even when it appeared earlier than the live icons.
    var represented = Set<String>()
    for row in rows where row.pid > 0 && !row.appOnly {
      represented.insert(row.bundle.lowercased())
    }
    var icons = Set<UUID>()
    var groups: [BarSection: [Target]] = [:]
    for row in rows where row.pid > 0 {
      let bundle = row.bundle
      guard !bundle.isEmpty, bundle == bundle.trimmingCharacters(in: .whitespacesAndNewlines),
        bundle.rangeOfCharacter(from: .controlCharacters) == nil
      else { continue }
      let group = rules.section(bundle)
      guard group != .privateItems, !collapsedOnly || group == .ordinary else { continue }
      if row.appOnly {
        guard represented.insert(bundle.lowercased()).inserted else { continue }
      } else {
        guard icons.insert(row.id).inserted else { continue }
      }
      groups[group, default: []].append(row)
    }

    sections = [BarSection.ordinary, .always].filter { groups[$0] != nil }
    self.section = sections.contains(section) ? section : (sections.first ?? .ordinary)
    let visible = groups[self.section] ?? []
    let size = min(8, max(1, capacity))
    pages = 1 + max(0, visible.count - 1) / size
    self.page = min(pages - 1, max(0, page))
    items = Array(visible.dropFirst(self.page * size).prefix(size))
  }
}
