import Foundation
import Testing

@testable import Qiqiao

private let stripRules = BarRules([
  "arrOfNormalHidden": ["文稿 >>> app.doc", "隐藏 >>> app.secret", "离线 >>> app.offline"],
  "arrOfForEverHidden": ["隐藏 >>> APP.SECRET"],
  "arrOfAlwaysDisplay": ["隐藏 >>> app.secret", "图像 >>> app.image"],
])

private func stripRow(_ bundle: String, pid: pid_t = 1, icon: Bool = false) -> Target {
  Target(pid: pid, name: "工具", detail: "相同标签", appOnly: !icon, bundle: bundle)
}

@Test func stripHidesPrivateEntriesAndSkipsOfflineOrInvalidBundles() {
  let rows = [
    stripRow("app.secret"), stripRow("App.Secret", icon: true), stripRow(" APP.SECRET "),
    stripRow("", icon: true), stripRow(" \n"), stripRow("app.offline", pid: 0),
    stripRow("app.image", pid: -1, icon: true),
  ]
  for section in BarSection.allCases {
    let empty = BarStripPage(rows: rows, rules: stripRules, section: section, page: .max, capacity: 0)
    #expect(empty.sections.isEmpty && empty.items.isEmpty)
    #expect(empty.section != .privateItems && empty.page == 0 && empty.pages == 1)
  }
}

@Test func stripFallbackSelectsOnlyAvailableGroupsInStableOrder() {
  let app = stripRow("APP.DOC")
  let extra = stripRow("app.image")
  let secret = stripRow("app.secret")
  let both = BarStripPage(
    rows: [extra, secret, app], rules: stripRules, section: .privateItems, page: 0, capacity: 8)
  #expect(both.sections == [.ordinary, .always])
  #expect(both.section == .ordinary && both.items.map(\.id) == [app.id])
  let only = BarStripPage(
    rows: [secret, stripRow("app.doc", pid: 0), extra], rules: stripRules,
    section: .ordinary, page: 3, capacity: 8)
  #expect(only.sections == [.always] && only.section == .always)
  #expect(only.items.map(\.id) == [extra.id] && only.page == 0)
}

@Test func stripKeepsDistinctLiveIconsAndFirstFallbackInCatalogOrder() {
  let first = stripRow("app.image", icon: true)
  let second = stripRow("APP.IMAGE", icon: true)
  let app = stripRow("other", pid: 5)
  let rows = [
    stripRow("App.Image"), first, app, stripRow("app.doc"), stripRow("OTHER", pid: 6),
    first, second, stripRow("other", pid: 0, icon: true), stripRow("app.image"),
  ]
  let page = BarStripPage(rows: rows, rules: stripRules, section: .always, page: 0, capacity: 8)
  #expect(page.section == .always)
  #expect(page.items.map(\.id) == [first.id, app.id, second.id])
}

@Test func stripClampsExtremePageAndCapacityWithoutDroppingItems() {
  let rows = (0..<17).map { stripRow("app.\($0)") }
  for (capacity, size) in [(Int.min, 1), (0, 1), (1, 1), (4, 4), (8, 8), (Int.max, 8)] {
    func slice(_ page: Int) -> BarStripPage {
      BarStripPage(rows: rows, rules: stripRules, section: .always, page: page, capacity: capacity)
    }
    let first = slice(.min)
    let last = slice(.max)
    #expect(first.page == 0 && first.items.count == size)
    #expect(first.pages == 1 + 16 / size && last.page == first.pages - 1)
    #expect(last.items.map(\.id) == [rows[16].id])
    let combined = (0..<first.pages).flatMap { slice($0).items }
    #expect(combined.map(\.id) == rows.map(\.id))
  }
  let exact = BarStripPage(
    rows: Array(rows.prefix(16)), rules: stripRules, section: .always, page: 2, capacity: 8)
  #expect(exact.pages == 2 && exact.page == 1 && exact.items.count == 8)
}

@Test func collapsedStripNeverFillsEmptySpaceWithOtherGroups() {
  let other = [stripRow("app.image", icon: true), stripRow("app.secret", icon: true)]
  let empty = BarStripPage(rows: other, rules: stripRules, section: .always, page: 0,
    capacity: 8, collapsedOnly: true)
  #expect(empty.items.isEmpty && empty.sections.isEmpty)
  let item = stripRow("app.doc", icon: true)
  let page = BarStripPage(rows: other + [item, stripRow("app.doc")], rules: stripRules,
    section: .privateItems, page: 0, capacity: 8, collapsedOnly: true)
  #expect(page.sections == [.ordinary])
  #expect(page.items.map(\.id) == [item.id])
}
