import Foundation
import Testing

@testable import Qiqiao

private func icon(_ pid: Int32 = 42, bundle: String = "design", app: Bool = false) -> Target {
  Target(pid: pid, name: "设计工具", detail: app ? "打开应用" : "正在编辑的文件", appOnly: app, bundle: bundle)
}
private let groups = BarRules([
  "arrOfNormalHidden": ["设计工具 >>> design", "计划 >>> plans"],
  "arrOfForEverHidden": ["隐藏 >>> hidden"],
])

@Test func barStaleTargetsDowngradeAndExpire() {
  let rules = BarRules()
  var cache = BarRecovery()
  let app = icon(app: true)
  let ids = [icon(), icon()]
  let full = cache.finish(rules: rules, live: ids, running: [app])
  #expect(full.count == 2)
  let pending = cache.pending(rules: rules, running: [app])
  #expect(pending.count == 1)
  #expect(pending[0].appOnly && pending[0].detail == "图标未确认")
  #expect(!ids.contains { $0.id == pending[0].id })
  let absent = cache.finish(rules: rules, live: [], running: [app])
  #expect(absent.count == 1 && cache.missing == [.always])
  let retry1 = cache.reserveRetry(at: .seconds(1))
  #expect(retry1)
  let retry30 = cache.reserveRetry(at: .seconds(30))
  #expect(!retry30)
  let retry31 = cache.reserveRetry(at: .seconds(31))
  #expect(retry31)
  #expect(cache.finish(rules: rules, live: ids, running: [icon(bundle: "new", app: true)]).isEmpty)
  #expect(cache.missing.isEmpty)
  #expect(cache.pending(rules: rules, running: [app]).isEmpty)
}

@Test func barRetryIsPerMissingGroupNotPerFile() {
  var cache = BarRecovery()
  let running = [icon(app: true), icon(43, bundle: "plans", app: true)]
  _ = cache.finish(rules: groups, live: [icon()], running: running)
  #expect(cache.missing.isEmpty)
  _ = cache.finish(
    rules: groups, live: [icon()], running: running + [icon(44, bundle: "hidden", app: true)])
  #expect(cache.missing == [.privateItems])
  #expect(BarRules(["arrOfForEverHidden": ["隐藏 >>> hidden"]]).initialSection == .always)
}

@MainActor @Test func barRetryRecoversThenThrottleAllowsManualScan() async {
  let c = Catalog()
  c.section = .always
  c.applyRules(groups)
  var count = 0
  let app = icon(app: true)
  c.refreshBar(apps: { [app] }, authorization: { .controls }, retryDelay: .zero) { _ in
    count += 1
    return count == 1 ? [] : [icon()]
  }
  #expect(c.section == .ordinary)
  #expect(c.filtered("sjgj").isEmpty)
  await c.waitForRefresh()
  #expect(count == 2 && !c.retrying && !c.loading)
  #expect(!c.groupUnavailable)
  #expect(c.filtered("设计").first?.appOnly == false)
  c.refreshBar(apps: { [app] }, authorization: { .controls }, retryDelay: .zero) { _ in
    count += 1
    return []
  }
  await c.waitForRefresh()
  #expect(count == 3 && c.groupUnavailable)
  #expect(c.filtered("").isEmpty)
  #expect(c.unavailableBarRules.count == 2)
  c.refreshBar(apps: { [app] }, authorization: { .controls }) { _ in
    count += 1
    return [icon()]
  }
  await c.waitForRefresh()
  #expect(count == 4 && !c.groupUnavailable)
}

@MainActor @Test func barPermissionChangeAndDismissInvalidateResults() async {
  let c = Catalog()
  let app = icon(app: true)
  var authorization = DesktopAccess.controls
  var calls = 0
  c.applyRules(groups)
  c.refreshBar(apps: { [app] }, authorization: { authorization }) { _ in
    calls += 1
    authorization = .needsPermission
    return [icon()]
  }
  await c.waitForRefresh()
  #expect(!c.trusted && !c.loading && !c.groupUnavailable)
  #expect(c.rows.allSatisfy { $0.appOnly })
  c.refreshBar(apps: { [app] }, authorization: { .sandbox }) { _ in
    calls += 1
    return []
  }
  #expect(calls == 1)
  c.refreshBar(apps: { [app] }, authorization: { .controls }) { _ in
    c.clear()
    return [icon()]
  }
  await c.waitForRefresh()
  #expect(c.rows.isEmpty && !c.loading && !c.retrying)
}

@Test func barOrderOnlyRecoveryRetainsOfflineAndNeverDuplicatesFallback() {
  let rules = BarRules(["arrOfAlwaysDisplay": ["未运行 >>> offline", "设计 >>> design"]])
  #expect(rules.imported && rules.hasRules)
  #expect(rules.initialSection == .always)
  let running = [icon(app: true), icon(43, app: true)]
  var cache = BarRecovery()
  let live = cache.finish(rules: rules, live: [icon(), icon(43)], running: running)
  #expect(live.map(\.pid) == [0, 42, 43])
  let pending = cache.pending(rules: rules, running: running)
  #expect(pending.map(\.pid) == [0, 42])
  let missing = cache.finish(rules: rules, live: [], running: running)
  #expect(missing.map(\.pid) == [0, 42])
  #expect(cache.missing == [.always])
  let stopped = cache.finish(rules: rules, live: [], running: [])
  #expect(stopped.map(\.pid) == [0, 0])
  #expect(cache.missing.isEmpty)
}

@MainActor @Test func barArrangementHidesOfflineRulesDuringScanAndRestoresOrderOnReturn() async {
  let c = Catalog()
  let rules = BarRules(["arrOfAlwaysDisplay": ["A >>> a", "B >>> b", "C >>> c"],
    "arrOfNormalHidden": ["D >>> d"], "arrOfForEverHidden": ["E >>> e"]])
  c.applyRules(rules)
  let a = icon(41, bundle: "a", app: true), b = icon(42, bundle: "b", app: true)
  let d = icon(44, bundle: "d", app: true)
  c.refreshBar(apps: { [a, d] }, authorization: { .controls }, retryDelay: .zero) { _ in
    [icon(41, bundle: "a"), icon(42, bundle: "b")]
  }
  #expect(c.arrangementRows.map(\.bundle) == ["a", "d"])
  await c.waitForRefresh()
  #expect(c.arrangementRows.map(\.bundle) == ["a", "d"])
  #expect(c.arrangementRows.last?.appOnly == true)
  #expect(c.rules == rules)
  c.refreshBar(apps: { [b, a] }, authorization: { .controls }) { _ in
    [icon(42, bundle: "b"), icon(41, bundle: "a")]
  }
  #expect(c.arrangementRows.map(\.bundle) == ["a", "b"])
  await c.waitForRefresh()
  #expect(c.arrangementRows.map(\.bundle) == ["a", "b"])
  c.refreshBar(apps: { [] }, authorization: { .needsPermission }) { _ in [] }
  #expect(c.arrangementRows.isEmpty)
  #expect(c.rules == rules)
}
