import Testing

@testable import Qiqiao

@Test func barCycleNeverRevealsPrivateItems() {
  let all = Set(BarSection.allCases)
  for available in [all, all.subtracting([.privateItems])] {
    #expect(BarSectionNavigation.next(from: .ordinary, available: available) == .always)
    #expect(BarSectionNavigation.next(from: .always, available: available) == .ordinary)
    #expect(BarSectionNavigation.next(from: .privateItems, available: available) == .ordinary)
  }
  for section in BarSection.allCases {
    #expect(BarSectionNavigation.next(from: section, available: []) == nil)
    #expect(BarSectionNavigation.next(from: section, available: [section, .privateItems]) == nil)
  }
  #expect(BarSectionNavigation.next(from: .privateItems, available: [.always]) == .always)
}

@MainActor @Test func barNavigationUsesCurrentRowsAndKeepsWindowCatalogUntouched() {
  let catalog = Catalog()
  let rules = BarRules([
    "arrOfAlwaysDisplay": ["图标 >>> extra"],
    "arrOfNormalHidden": ["普通 >>> visible", "私密 >>> quiet"],
    "arrOfForEverHidden": ["私密 >>> QUIET"],
  ])
  let app = Target(pid: 31, name: "其他", detail: "", appOnly: true, bundle: "extra")
  catalog.rows = [app]
  #expect(catalog.availableBarSections.isEmpty)
  #expect(!catalog.chooseBarSection(.always))
  #expect(!catalog.cycleBarSection())
  #expect(catalog.section == .ordinary)

  catalog.applyRules(rules)
  var reads = 0
  catalog.refreshBar(
    apps: {
      reads += 1
      return [app, Target(pid: 32, name: "普通", detail: "", appOnly: true, bundle: "visible"),
        Target(pid: 33, name: "私密", detail: "", appOnly: true, bundle: "quiet")]
    }, authorization: { .sandbox }
  ) { _ in
    Issue.record("Group navigation must never scan the desktop")
    return []
  }
  let original = catalog.rows.map(\.id)
  #expect(catalog.availableBarSections == [.ordinary, .always, .privateItems])
  #expect(catalog.cycleBarSection())
  #expect(catalog.section == .always)
  #expect(catalog.cycleBarSection())
  #expect(catalog.section == .ordinary)
  #expect(catalog.chooseBarSection(.privateItems))
  #expect(catalog.section == .privateItems)
  #expect(catalog.filtered("").map { $0.bundle.lowercased() } == ["quiet"])
  #expect(catalog.rows.map(\.id) == original)

  catalog.rows = [app, app]
  #expect(catalog.availableBarSections == [.always])
  #expect(catalog.cycleBarSection())
  #expect(catalog.section == .always)
  #expect(!catalog.cycleBarSection())
  #expect(!catalog.chooseBarSection(.privateItems))
  #expect(catalog.section == .always)
  #expect(reads == 1)
  catalog.clear()
  #expect(catalog.availableBarSections.isEmpty)
}

@MainActor @Test func barNavigationWaitsForLiveIconsAndRespectsNewChoices() async {
  let icon = Target(pid: 31, name: "其他", detail: "图标", appOnly: false, bundle: "extra")
  for action in ["next", "explicit", "same", "cancel", "close", "empty", "replace"] {
    let catalog = Catalog()
    catalog.applyRules(BarRules(["arrOfNormalHidden": ["普通 >>> visible"]]))
    func scan() {
      catalog.refreshBar(apps: { [icon] }, authorization: { .controls }) { _ in
        action == "empty" ? [] : [icon]
      }
    }
    scan()
    var misses = 0
    #expect(catalog.availableBarSections.isEmpty)
    catalog.navigateBar(to: action == "explicit" ? .always : nil) { misses += 1 }
    #expect(misses == 0)
    switch action {
    case "same": catalog.section = .ordinary
    case "cancel": catalog.cancelBarNavigation()
    case "close": catalog.clear()
    case "replace": scan()
    default: break
    }
    await catalog.waitForRefresh()
    let moved = ["next", "explicit", "replace"].contains(action)
    #expect(catalog.section == (moved ? .always : .ordinary))
    #expect(misses == (action == "empty" ? 1 : 0))
  }
}

@MainActor @Test func barPageMissPreservesSearchButNeverCarriesPrivateTextOut() {
  let c = Catalog()
  c.applyRules(BarRules(["arrOfNormalHidden": ["日历 >>> calendar"],
    "arrOfForEverHidden": ["私密 >>> quiet"]]))
  c.refreshBar(apps: { ["calendar","quiet"].map { Target(pid: 42, name: $0, detail: "", appOnly: true, bundle: $0) } }, authorization: { .sandbox }) { _ in [] }
  c.barQuery = "rl"
  var misses = 0
  for destination in [nil, BarSection.always, .ordinary] {
    c.navigateBar(to: destination) { misses += 1 }
    #expect(c.section == .ordinary && c.barQuery == "rl")
  }
  #expect(misses == 2)
  c.navigateBar(to: .privateItems) { misses += 1 }
  #expect(c.section == .privateItems && c.barQuery.isEmpty)
  c.barQuery = "私密"
  c.rows = []
  c.navigateBar(to: nil) { misses += 1 }
  #expect(misses == 3 && c.section == .ordinary && c.barQuery.isEmpty)
  c.barQuery = "rl"
  c.clear()
  #expect(c.barQuery.isEmpty)
}

@MainActor @Test func barDelayedPageDoesNotEraseEditsOrJumpAfterClearing() async {
  let icon = Target(pid: 12, name: "设计工具", detail: "图标", appOnly: false, bundle: "design")
  for action in ["success", "miss", "edit", "clear"] {
    let c = Catalog()
    c.applyRules(BarRules(["arrOfNormalHidden": ["日历 >>> calendar"]]))
    c.refreshBar(apps: { [icon] }, authorization: { .controls }) { _ in
      action == "miss" ? [] : [icon]
    }
    c.barQuery = "rl"
    var misses = 0
    c.navigateBar(to: nil) { misses += 1 }
    #expect(c.loading && c.section == .ordinary && c.barQuery == "rl")
    if action == "edit" { c.barQuery = "新查找" }
    if action == "clear" { c.barQuery = "" }
    await c.waitForRefresh()
    #expect(c.section == (action == "success" ? .always : .ordinary))
    #expect(c.barQuery == (action == "edit" ? "新查找" : action == "miss" ? "rl" : ""))
    #expect(misses == (action == "miss" ? 1 : 0))
  }
}
