import Foundation
import Testing

@testable import Qiqiao

@MainActor @Test func clearingWindowRestrictionsKeepsTheChosenSortOrder() {
  let catalog = Catalog()
  catalog.filters = WindowFilter(pid: 23, windowScope: .minimized, alphabetical: true, visibility: .hidden)
  #expect(catalog.filters.restrictionCount == 3)
  catalog.clearWindowFilters()
  #expect(catalog.filters.restrictionCount == 0 && catalog.filters.alphabetical)
  #expect(!catalog.loading)
}

@Test func scopeAndPinyin() {
  let screen = CGRect(x: -1200, y: 0, width: 1200, height: 900)
  let a = Target(pid: 1, name: "七巧", detail: "文档", appOnly: false, minimized: true, bounds: screen)
  let b = Target(
    pid: 2, name: "应用", detail: "文档", appOnly: false, bounds: screen.offsetBy(dx: 1200, dy: 0))
  let c = Target(pid: 1, name: "七巧", detail: "窗口", appOnly: false)
  let index = TargetNameIndex()
  #expect(a.matches("qq", index: index))
  #expect(a.matches("qiqiao", index: index))
  #expect(WindowFilter(screenOnly: true).apply([a, b, c], screen: screen).map(\.id) == [a.id])
  #expect(
    WindowFilter(pid: 1, windowScope: .minimized).apply([a, b, c], screen: nil).map(\.id) == [a.id])
  #expect(WindowFilter(screenOnly: true).apply([a], screen: nil).isEmpty)
}

@Test func sandboxNeverPromisesWindowControl() {
  #expect(DesktopAccess.resolve(sandboxed: true, authorized: true) == .sandbox)
  #expect(DesktopAccess.resolve(sandboxed: true, authorized: false) == .sandbox)
  #expect(DesktopAccess.resolve(sandboxed: false, authorized: false) == .needsPermission)
  #expect(DesktopAccess.resolve(sandboxed: false, authorized: true) == .controls)
}
@Test func applicationScopeAcrossDisplays() {
  let a = Target(pid: 1, name: "文稿", detail: "", appOnly: true)
  let b = Target(pid: 2, name: "信息", detail: "", appOnly: true)
  let left = CGRect(x: -1000, y: 0, width: 900, height: 500)
  let right = left.offsetBy(dx: 1100, dy: 0)
  let apps = DesktopAccess.applications(
    [b, a],
    windows: [
      WindowSurface(number: 1, pid: 1, bounds: left),
      WindowSurface(number: 2, pid: 1, bounds: right),
      WindowSurface(number: 3, pid: 3, bounds: right),
    ])
  #expect(apps.map(\.pid) == [2, 1])
  #expect(apps.allSatisfy { $0.appOnly })
  #expect(apps.last?.surfaces.count == 2)
  for screen in [left, right] {
    let visible = WindowFilter(screenOnly: true).apply(apps, screen: screen)
    #expect(visible.map(\.pid) == [1])
    #expect(visible.first?.surfaces.map(\.bounds) == [screen])
    #expect(visible.first?.id == apps.last?.id)
  }
  #expect(WindowFilter(screenOnly: true).apply(apps, screen: nil).isEmpty)
}

@Test func sharedNameDoesNotConflateWindowTitleBundleOrSelection() {
  let index = TargetNameIndex()
  let a = Target(pid: 2, name: "七巧", detail: "会议记录", appOnly: false, bundle: "org.left")
  let b = Target(pid: 3, name: "七巧", detail: "草稿", appOnly: false, bundle: "org.right")
  let rows = [a, b]
  for (query, expected) in [("qq", rows), ("草稿", [b]), ("LEFT", [a]), ("qiqiao", rows),
    ("记录", [a]), ("不存在", []), ("", rows)] {
    #expect(rows.filter { $0.matches(query, index: index) }.map(\.id) == expected.map(\.id))
  }
  var list = CycleList()
  list.freeze(rows, order: [2, 3])
  list.edit(.type("qq"))
  #expect(list.rows.map(\.id) == rows.map(\.id))
  list.move(1)
  list.edit(.type("x"))
  #expect(list.rows.isEmpty && list.current == nil)
  list.edit(.erase)
  #expect(list.rows.map(\.id) == rows.map(\.id))
}

@Test func cycleTitlePinyinRetainsRealWindowIdentity() {
  let a = Target(pid: 1, name: "Notes", detail: "盲测计划", appOnly: false)
  let b = Target(pid: 2, name: "Notes", detail: "日程", appOnly: false)
  let c = Target(pid: 3, name: "Other", detail: "盲测", appOnly: true)
  var list = CycleList()
  list.freeze([a, b, c], order: [])
  for query in ["mc", "mangce", "MANG", "盲测计划"] {
    list.edit(.clearQuery)
    list.edit(.type(query))
    #expect(list.rows.map(\.id) == [a.id])
  }
}
