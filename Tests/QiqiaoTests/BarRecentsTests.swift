import Foundation
import Testing

@testable import Qiqiao

private func recentTarget(_ id: String, pid: Int32 = 12, detail: String = "图标", app: Bool = false)
  -> Target
{
  Target(pid: pid, name: "应用", detail: detail, appOnly: app, bundle: id)
}

@Test func barRecentsUseOnlyLiveApplicationIdentitiesAfterRefresh() {
  var list = BarRecents()
  let original = recentTarget("org.Reader", detail: "图标二")
  list.record(original, query: "阅读")
  let offline = recentTarget("org.reader", pid: 0, app: true)
  let reusedPID = recentTarget("org.always", pid: original.pid)
  #expect(list.recent(in: [offline, reusedPID]).isEmpty)
  let first = recentTarget("org.reader", pid: 34, detail: "图标一")
  let second = recentTarget("org.reader", pid: 34, detail: "图标二")
  // Two icons are one application shortcut. Never match a previously clicked label.
  #expect(list.recent(in: [offline, first, second]).map(\.id) == [first.id])
  #expect(list.recent(in: [second, first]).map(\.id) == [second.id])
  let fallback = recentTarget("ORG.READER", pid: 55, app: true)
  #expect(list.recent(in: [fallback]).map(\.id) == [fallback.id])
}

@Test func barRecentsKeepSixDistinctAppsInMostRecentOrder() {
  var list = BarRecents()
  let apps = (0..<8).map { recentTarget("org.app\($0)") }
  for app in apps { list.record(app, query: "") }
  #expect(list.recent(in: apps).map(\.id) == apps.suffix(6).reversed().map(\.id))
  list.record(recentTarget("ORG.APP4"), query: "")
  #expect(list.recent(in: apps).map(\.id) == [4, 7, 6, 5, 3, 2].map { apps[$0].id })
  #expect(list.recent(in: [apps[2], apps[5], apps[3]]).map(\.id) == [5, 3, 2].map { apps[$0].id })
}

@Test func barRecentsBoundSearchTextAndClearEverything() {
  var list = BarRecents()
  let app = recentTarget("org.example")
  list.record(recentTarget("  "), query: "无标识")
  list.record(recentTarget("org.offline", pid: 0), query: "离线")
  #expect(list.isEmpty && list.lastQuery.isEmpty)
  list.record(app, query: "  查找 🔎  ")
  list.record(app, query: "")
  list.record(app, query: " \n ")
  #expect(!list.isEmpty && list.lastQuery == "查找 🔎")
  list.record(app, query: String(repeating: "七", count: 150))
  #expect(list.lastQuery == String(repeating: "七", count: 128))
  let symbol = "👨‍👩‍👧‍👦"
  list.record(app, query: String(repeating: symbol, count: 130))
  #expect(list.lastQuery == String(repeating: symbol, count: 512 / symbol.utf8.count))
  list.clear()
  #expect(list.isEmpty && list.lastQuery.isEmpty && list.recent(in: [app]).isEmpty)
}

@Test func barRecentsEvictSearchOwnerWithoutStoringASeventhIdentity() {
  var history = BarRecents()
  history.record(recentTarget("Demo"), query: "qq", section: .ordinary)
  history.record(recentTarget("bad", pid: 0), query: "离线", section: .always)
  history.record(recentTarget("quiet"), query: "私密", section: .privateItems)
  history.record(recentTarget("huge"), query: "A" + String(repeating: "\u{301}", count: 300))
  #expect(history.lastQuery == "qq" && history.queryBundle == "demo")
  for i in 0..<5 { history.record(recentTarget("demo.\(i)"), query: "") }
  #expect(history.queryBundle == nil && history.lastQuery == "qq" && history.querySection == .ordinary)
  history.clear()
  #expect(history == BarRecents())
}
