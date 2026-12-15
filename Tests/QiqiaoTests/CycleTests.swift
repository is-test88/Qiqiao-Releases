import AppKit
import Testing

@testable import Qiqiao

private func row(_ pid: Int32) -> Target {
  Target(pid: pid, name: "应用", detail: "同名文档", appOnly: false)
}
@Test func cyclePreservesPendingInputAndOrder() {
  let a = row(1)
  let b = row(1)
  let c = row(2)
  var list = CycleList()
  list.move(1)
  list.freeze([c, a, b], order: [1, 2, 1], active: 1)
  #expect(list.current?.id == b.id)
  list.freeze([c], order: [2])
  list.move(-1)
  #expect(list.current?.id == a.id)
  list.move(-1)
  #expect(list.current?.id == c.id)
  list.move(1)
  #expect(list.current?.id == a.id)
}
@Test func reverseBeforeScanAndVisibleRange() {
  var list = CycleList()
  list.move(-1)
  #expect(list.current == nil)
  list.freeze((1...10).map { row(Int32($0)) }, order: [])
  #expect(list.current?.pid == 10)
  #expect(list.visible.count == 5)
  #expect(list.visible.last?.pid == 10)
  list.move(1)
  #expect(list.visible.first?.pid == 1)
}

@Test func pendingSearchNeverFallsThroughToUnfilteredTarget() {
  var list = CycleList()
  let app = Target(pid: 9, name: "七巧", detail: "版本计划", appOnly: true)
  list.move(1)
  list.edit(.type("qq"))
  list.freeze([row(1), app], order: [1])
  #expect(list.current?.id == app.id)
  list.edit(.type("x"))
  #expect(list.rows.isEmpty && list.current == nil && !list.loading)
  list.freeze([row(9)], order: [])
  #expect(list.rows.isEmpty)
  list.edit(.erase)
  #expect(list.current?.id == app.id)
  list.edit(.erase)
  list.edit(.erase)
  #expect(!list.searching && list.rows.count == 2)
  list.edit(.type("计划"))
  #expect(list.current?.id == app.id)
}

@Test func hoverSelectsVisibleRowsWithoutScrolling() {
  var list = CycleList()
  let items = (1...12).map { row(Int32($0)) }
  list.freeze(items, order: [])
  list.anchor(CGPoint(x: 50, y: 50))
  list.move(6)
  let before = list.visible.map(\.id)
  list.hover(before.last!, at: CGPoint(x: 51, y: 49))
  #expect(list.current?.id == items[6].id)
  list.hover(items[0].id, at: CGPoint(x: 50, y: 90))
  #expect(list.current?.id == items[6].id)
  list.hover(before.last!, at: CGPoint(x: 50, y: 90))
  #expect(list.visible.map(\.id) == before)
  #expect(list.current?.id == before.last)
  list.move(1)
  #expect(list.current?.id == items[9].id)
}

@Test @MainActor func cycleReadsUnmodifiedKeysAndPreservesVim() throws {
  func action(
    _ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = .option,
    searching: Bool = false
  ) throws -> CycleAction {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
        context: nil, characters: "∆", charactersIgnoringModifiers: text, isARepeat: false,
        keyCode: code))
    return CycleAction.read(event, searching: searching)
  }
  #expect(try action(38, "j") == .move(1))
  #expect(try action(4, "h") == .move(-1))
  #expect(try action(44, "/") == .search)
  #expect(try action(38, "j", searching: true) == .type("j"))
  #expect(try action(12, "q") == .type("q"))
  #expect(try action(48, "\t") == .ignore)
  #expect(try action(48, "\t", .shift) == .move(-1))
  #expect(try action(53, "") == .cancel)
  #expect(try action(116, "") == .group(-1))
  #expect(try action(121, "", searching: true) == .group(1))
  #expect(try action(121, "", .command) == .cancel)
  #expect(try action(36, "") == .confirm)
  #expect(try action(9, "v", .command) == .cancel)
}

@Test func explicitSearchAcceptsVimLettersAndBoundsInput() {
  var list = CycleList()
  list.freeze([row(1), row(2)], order: [])
  list.edit(.search)
  list.edit(.type("j"))
  list.edit(.erase)
  #expect(list.explicitSearch && list.searching && list.current != nil)
  list.edit(.type(String(repeating: "x", count: 64)))
  list.edit(.type("y"))
  #expect(list.query.count == 64)
  #expect(list.current == nil)
}

@Test func releaseDuringScanIsBoundedAndNeverSelectsEmptyResults() {
  let start = ContinuousClock.now
  var list = CycleList()
  var release = CycleRelease()
  #expect(release.decision(at: start, held: false, list: list) == .wait)
  list.freeze([row(3)], order: [])
  #expect(release.decision(at: start + .milliseconds(851), held: false, list: list) == .cancel)
  #expect(release.decision(at: start + .seconds(1), held: true, list: list) == .wait)
  #expect(release.decision(at: start + .seconds(2), held: false, list: list) == .confirm)
  list.edit(.type("zzzz"))
  #expect(release.decision(at: start + .seconds(2), held: false, list: list) == .cancel)
  list.edit(.search)
  #expect(release.decision(at: start + .seconds(5), held: false, list: list) == .wait)
  list.edit(.erase)
  #expect(release.decision(at: start + .seconds(6), held: false, list: list) == .wait)
}

@Test func cycleAbsentForegroundDoesNotSkipFirstItem() {
  for order in CycleOrder.allCases {
    for active: pid_t? in [nil, 7] {
      for step in [1, 2, -1, -2] {
        let entries = (1...4).map { row(Int32($0)) }
        var list = CycleList()
        list.move(step)
        list.freeze(entries, order: [7, 2], sorting: order, active: active)
        let expected = step > 0 ? step - 1 : entries.count + step
        #expect(list.current?.id == list.rows[expected].id)
      }
    }
  }
}

@Test func cycleAdaptivePagingAndHoverRespectVisibleTargets() throws {
  let entries = (1...17).map { row(Int32($0)) }
  for capacity in [1, 2, 3, 5, 7] {
    var list = CycleList(capacity: capacity)
    list.move(-1)
    list.freeze(entries, order: [])
    #expect(list.visible.count == capacity)
    #expect(list.visible.last?.id == entries.last?.id)
    list.anchor(.zero)
    list.hover(entries[0].id, at: CGPoint(x: 90, y: 1))
    #expect(list.cursor == 16)
    let first = try #require(list.visible.first)
    list.hover(first.id, at: CGPoint(x: 80, y: 1))
    #expect(list.current?.id == first.id)
    for _ in 0..<35 {
      list.move(1)
      #expect(list.visible.count == capacity)
      #expect(list.visible.contains { $0.id == list.current?.id })
    }
  }
}

@MainActor @Test func cycleApplicationCatalogDoesNotWaitForAXOrReuseOldTargets() throws {
  _ = NSApplication.shared
  let model = Model()
  let catalog = model.catalog
  catalog.refresh(bar: false, applicationsOnly: true)
  defer { catalog.clear() }
  #expect(!catalog.loading)
  #expect(catalog.rows.allSatisfy { $0.appOnly && $0.pid > 0 && $0.pid != getpid() })
  #expect(Set(catalog.rows.map(\.pid)).count == catalog.rows.count)
  let old = catalog.rows.first ?? Target(pid: -1, name: "示例", detail: "", appOnly: true)
  catalog.refresh(bar: false, applicationsOnly: true)
  try #require(!catalog.rows.contains { $0.id == old.id })
  var hidden = false
  model.hide = { hidden = true }
  catalog.open(old, bar: false, model: model)
  #expect(!hidden && model.note == "列表已更新，请重新选择")
}

@Test func cycleApplicationRowsKeepHiddenAndWindowlessTargetsSeparate() throws {
  let apps = (1...3).map { pid in
    Target(pid: Int32(pid), name: "同名", detail: "", appOnly: true, bundle: "demo.\(pid)", hidden: pid == 2)
  }
  let windows = (1...3).map { n in
    WindowSurface(number: UInt32(n), pid: 1, bounds: CGRect(x: 0, y: 0, width: 200, height: 300))
  }
  let rows = DesktopAccess.applications(apps, windows: windows)
  try #require(rows.count == 3)
  #expect(rows[0].surfaces.count == 3 && rows[0].appOnly)
  #expect(rows[1].hidden && !rows[1].canPreview)
  #expect(!rows[2].hidden && rows[2].detail == "未检测到可见窗口")
  var list = CycleList(capacity: 1)
  list.move(-1)
  list.freeze(rows, order: [1], active: 1)
  #expect(list.current?.id == rows[2].id)
  list.move(-1)
  #expect(list.current?.id == rows[1].id)
}

@Test func cycleWindowScopeKeepsOriginalForegroundAnchor() {
  var front = row(1)
  front.fullScreen = true
  var sibling = row(1)
  sibling.fullScreen = false
  var other = row(2)
  other.fullScreen = false
  let app = Target(pid: 3, name: "应用入口", detail: "", appOnly: true)
  for step in [1, -1] {
    var list = CycleList()
    list.move(step)
    list.freeze([front, sibling, other, app], order: [1, 2], active: 1, scope: .regular)
    #expect(list.rows.map(\.id) == [sibling.id, other.id])
    // Excluding the foreground window must not make its sibling the new anchor.
    #expect(list.current?.id == (step == 1 ? sibling.id : other.id))
  }
}

@Test func cycleWindowScopeAndRulesStayFrozenAcrossSearch() throws {
  var minimized = row(1)
  minimized.minimized = true
  minimized.detail = "保留"
  var blocked = row(2)
  blocked.minimized = true
  blocked.detail = "机密"
  var normal = row(3)
  normal.detail = "普通"
  var rules = CycleRules()
  try rules.add(CycleRule(bundle: "", name: "", title: "机密"))
  var list = CycleList()
  list.edit(.type("普"))
  list.freeze([minimized, blocked, normal], order: [], rules: rules, scope: .minimized)
  #expect(list.hasCandidates && list.rows.isEmpty)
  list.freeze([normal, blocked], order: [], scope: .all)
  list.edit(.erase)
  #expect(list.rows.map(\.id) == [minimized.id])
  list.edit(.type("机"))
  #expect(list.current == nil)
  list.edit(.erase)
  #expect(list.current?.id == minimized.id)
}

@Test func cycleApplicationFallbackBypassesWindowScopeOnly() throws {
  let app = Target(pid: 1, name: "文稿", detail: "", appOnly: true, bundle: "example.writer")
  let blocked = Target(pid: 2, name: "阅读", detail: "", appOnly: true, bundle: "example.reader")
  var rules = CycleRules()
  try rules.add(CycleRule(bundle: blocked.bundle, name: blocked.name))
  for scope in WindowScope.allCases where scope != .all {
    var appearance = CycleAppearance()
    appearance.windowScope = scope
    for appsOnly in [true, false] {
      appearance.appsOnly = appsOnly
      for trusted in [true, false] {
        let effective = appearance.scopeForCycle(trusted: trusted)
        let fallback = appsOnly || !trusted
        #expect(effective == (fallback ? .all : scope))
        var list = CycleList()
        list.freeze([app, blocked], order: [], rules: rules, scope: effective)
        #expect(list.rows.map(\.id) == (fallback ? [app.id] : []))
        #expect(list.hasCandidates == fallback)
      }
    }
  }
}

@Test func cycleEmptyScopeCanExplainWhileHeldButNeverConfirmsOrTrapsSearch() {
  var list = CycleList()
  list.edit(.search)
  list.freeze([row(10)], order: [], scope: .fullScreen)
  var release = CycleRelease()
  #expect(!list.hasCandidates)
  #expect(release.decision(at: .now, held: true, list: list) == .wait)
  #expect(release.decision(at: .now, held: false, list: list) == .cancel)
}

@Test func directSearchSurvivesEmptyCatalogAndCommittedTextReplacement() {
  var list = CycleList()
  list.openSearch()
  list.freeze([], order: [])
  var release = CycleRelease()
  #expect(release.decision(at: .now, held: false, list: list) == .wait)
  #expect(list.current == nil)
  list = CycleList()
  list.openSearch()
  list.freeze([row(1)], order: [])
  list.replaceQuery("不存在")
  #expect(list.current == nil)
  list.replaceQuery("同名")
  #expect(list.current?.pid == 1)
  list.replaceQuery(String(repeating: "文", count: 100))
  #expect(list.query.count == 64)
  list.replaceQuery("")
  #expect(list.current?.pid == 1)
}
