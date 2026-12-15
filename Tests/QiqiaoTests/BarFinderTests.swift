import Testing
@testable import Qiqiao

@MainActor @Test func barFinderRestrictedSearchAndHiddenRecents() {
  let c = Catalog()
  let app = Target(pid: 44, name: "设计工具", detail: "旧值", appOnly: false, bundle: "design")
  let hidden = Target(pid: 45, name: "私密", detail: "", appOnly: true, bundle: "quiet")
  func reload(_ mode: DesktopAccess) {
    c.refreshBar(apps: { [app, hidden, app] }, authorization: { mode }) { _ in
      Issue.record("Restricted search must not start scanning")
      return []
    }
  }
  reload(.sandbox)
  #expect(c.listedBarRows.isEmpty && c.filtered("sjgj").isEmpty)
  c.applyRules(BarRules(["arrOfAlwaysDisplay": ["设计工具 >>> design"]]))
  reload(.sandbox)
  #expect(c.filtered("sjgj").count == 1)
  #expect(c.filtered("sheji").first?.appOnly == true)
  #expect(c.filtered("旧值").isEmpty)
  c.rememberBar(app, query: "sjgj", section: .always, revision: c.recentRevision)
  #expect(c.barRecents.lastQuery == "sjgj")
  let revision = c.recentRevision
  c.applyRules(BarRules(["arrOfForEverHidden": ["私密 >>> quiet"]]))
  reload(.needsPermission)
  #expect(c.filtered("私密").isEmpty)
  #expect(c.barRecents.isEmpty)
  c.rememberBar(app, query: "旧请求", section: .always, revision: revision)
  c.rememberBar(hidden, query: "私密", section: .privateItems, revision: c.recentRevision)
  #expect(c.barRecents.isEmpty && c.barRecents.lastQuery.isEmpty)
  c.section = .privateItems
  #expect(c.filtered("私密").first?.appOnly == true)
  #expect(QuickAction.findBar.suggestion.label == "⌥⌘F")
  #expect(QuickAction.toggleAwake.rawValue == 11)
}

@MainActor @Test func barSearchOffersOnlyPublicMatchesAndRechecksBeforeSwitching() {
  let c = Catalog()
  let calendar = Target(pid: 42, name: "日历", detail: "", appOnly: true, bundle: "calendar")
  let design = Target(pid: 43, name: "设计工具", detail: "", appOnly: true, bundle: "design")
  let hidden = Target(pid: 44, name: "私密", detail: "", appOnly: true, bundle: "quiet")
  func refresh(_ apps: [Target]) {
    c.refreshBar(apps: { apps }, authorization: { .sandbox }) { _ in
      Issue.record("A search hint must not scan the desktop")
      return []
    }
  }
  c.applyRules(BarRules(["arrOfNormalHidden": ["日历 >>> calendar"], "arrOfAlwaysDisplay": ["设计工具 >>> design"],
    "arrOfForEverHidden": ["私密 >>> QUIET"]]))
  refresh([calendar, design, hidden])
  #expect(c.filtered("sjgj").isEmpty)
  #expect(c.publicAlternative(for: "sjgj") == .always)
  #expect(c.publicAlternative(for: "私密") == nil)
  #expect(c.publicAlternative(for: "sm") == nil)
  #expect(c.publicAlternative(for: " ") == nil)
  c.followBarMatch(.privateItems, query: "私密")
  #expect(c.section == .ordinary)
  c.followBarMatch(.always, query: "sjgj")
  #expect(c.filtered("sjgj").map(\.bundle) == ["design"])
  #expect(c.publicAlternative(for: "日历") == .ordinary)
  #expect(c.barRecents.isEmpty)
  c.section = .privateItems
  #expect(c.publicAlternative(for: "设计") == nil)
  c.followBarMatch(.always, query: "设计")
  #expect(c.section == .privateItems)
  c.section = .ordinary
  refresh([calendar, hidden])
  c.followBarMatch(.always, query: "sjgj")
  #expect(c.section == .ordinary)
  refresh([calendar, design])
  c.followBarMatch(.always, query: "应用入口")
  #expect(c.section == .ordinary)
  c.clear()
  #expect(c.publicAlternative(for: "sjgj") == nil)
}

@MainActor @Test func barRestoredQueryFollowsTheSelectedBundleAcrossPublicMoves() {
  let c = Catalog()
  let a = Target(pid: 41, name: "设计工具", detail: "", appOnly: true, bundle: "Demo.A")
  let b = Target(pid: 42, name: "设计工具", detail: "", appOnly: true, bundle: "Demo.B")
  func assign(_ bundle: String) {
    c.applyRules(BarRules(["arrOfNormalHidden": ["设计工具 >>> " + bundle], "arrOfAlwaysDisplay": ["设计工具 >>> demo.a", "设计工具 >>> demo.b"]]))
    c.refreshBar(apps: { [a, b] }, authorization: { .sandbox }) { _ in
      Issue.record("Restoring the query must not initiate a scan")
      return []
    }
  }
  assign("demo.a")
  c.rememberBar(a, query: "sjgj", section: .ordinary, revision: c.recentRevision)
  c.rememberBar(b, query: "", section: .always, revision: c.recentRevision)
  assign("demo.b")
  c.section = c.lastSection
  #expect(c.section == .always)
  #expect(c.filtered(c.barRecents.lastQuery).map(\.bundle) == ["Demo.A"])
  assign("demo.a")
  c.section = c.lastSection
  #expect(c.section == .ordinary)
  #expect(c.filtered(c.barRecents.lastQuery).map(\.bundle) == ["Demo.A"])
}

@MainActor @Test func barOldSearchMenuCannotReviveClearedPrivateOrReplacedQuery() {
  let c = Catalog()
  let app = Target(pid: 1, name: "设计工具", detail: "", appOnly: true, bundle: "demo")
  c.refreshBar(apps: { [app] }, authorization: { .sandbox }) { _ in [] }
  let revision = c.recentRevision
  c.rememberBar(app, query: "sj", section: .always, revision: revision)
  let first = c.barRecents
  c.rememberBar(app, query: "sheji", section: .always, revision: revision)
  #expect(c.restoreBarQuery(first, revision: revision) == nil)
  c.clearBarRecents()
  c.rememberBar(app, query: "sj", section: .always, revision: c.recentRevision)
  #expect(c.restoreBarQuery(first, revision: revision) == nil)
  #expect(c.barSearchFocus == nil)
  let next = c.recentRevision
  #expect(c.restoreBarQuery(first, revision: next) == "sj")
  let focus = c.barSearchFocus
  #expect(focus != nil)
  c.applyRules(BarRules(["arrOfForEverHidden": ["设计工具 >>> demo"]]))
  c.refreshBar(apps: { [app] }, authorization: { .sandbox }) { _ in [] }
  #expect(c.restoreBarQuery(first, revision: next) == nil)
  #expect(c.barSearchFocus == focus && c.barRecents.isEmpty)
  #expect(c.section != .privateItems)
}
