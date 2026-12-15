import Foundation
import Testing

@testable import Qiqiao

private func instanceRow(
  _ generation: TimeInterval, _ detail: String = "", bundle: String = "design", pid: Int32 = 42
) -> Target {
  Target(
    pid: pid, name: bundle, detail: detail, appOnly: detail.isEmpty, bundle: bundle,
    launched: Date(timeIntervalSinceReferenceDate: generation))
}

@Test func barInstanceRecoveryRejectsOldIconAndKeepsCurrentLaunchInFallback() throws {
  let old = instanceRow(10, "旧文稿")
  let current = instanceRow(20)
  let rules = BarRules(["arrOfNormalHidden": ["设计 >>> design"]])
  var recovery = BarRecovery()
  let rows = recovery.finish(rules: rules, live: [old], running: [current])
  try #require(rows.count == 1)
  let fallback = rows[0]
  #expect(fallback.appOnly && fallback.id != old.id && fallback.detail != old.detail)
  #expect(fallback.pid == current.pid && fallback.bundle == current.bundle)
  #expect(fallback.launched == current.launched)
  #expect(recovery.missing == [.ordinary])

  let fresh = instanceRow(20, "新文稿")
  let verified = recovery.finish(rules: rules, live: [old, fresh], running: [current])
  #expect(verified.map(\.id) == [fresh.id])
  #expect(recovery.missing.isEmpty)

  // A discovered application outside the saved layout uses a separate fallback path.
  var discovered = BarRecovery()
  _ = discovered.finish(rules: BarRules(), live: [fresh], running: [current])
  let pending = discovered.pending(rules: BarRules(), running: [current])
  try #require(pending.count == 1)
  #expect(pending[0].appOnly && pending[0].launched == current.launched)
  #expect(pending[0].id != fresh.id && pending[0].detail != fresh.detail)
}

@MainActor @Test func barInstanceRetryScansReplacementEvenWhenPIDAndBundleAreReused() async {
  let oldApp = instanceRow(10)
  let oldIcon = instanceRow(10, "旧文稿")
  let newApp = instanceRow(20)
  let newIcon = instanceRow(20, "新文稿")
  let catalog = Catalog()
  catalog.applyRules(BarRules(["arrOfNormalHidden": ["设计 >>> design"]]))
  var running = oldApp
  var scans = [[UUID]]()
  catalog.refreshBar(apps: { [running] }, authorization: { .controls }, retryDelay: .zero) { apps in
    scans.append(apps.map(\.id))
    if scans.count == 1 {
      // The app restarted while the first scan was in flight.
      running = newApp
      return [oldIcon]
    }
    #expect(catalog.retrying)
    #expect(catalog.rows.count == 1 && catalog.rows.first?.appOnly == true)
    #expect(catalog.rows.first?.launched == newApp.launched)
    #expect(catalog.filtered("旧文稿").isEmpty)
    return [newIcon]
  }
  await catalog.waitForRefresh()
  #expect(scans == [[oldApp.id], [newApp.id]])
  #expect(catalog.filtered("").map(\.id) == [newIcon.id])
  #expect(!catalog.groupUnavailable && !catalog.retrying && !catalog.loading)
}

@MainActor @Test func barInstancePermissionCyclePreservesCustomSectionOrder() async throws {
  let rules = try BarRules([
    "arrOfNormalHidden": ["设计 >>> design"],
    "arrOfAlwaysDisplay": ["甲 >>> alpha", "设计 >>> design", "乙 >>> beta"],
  ]).reordered(bundle: "beta", by: -1)
  let catalog = Catalog()
  catalog.applyRules(rules)
  func rows(_ generation: TimeInterval, icons: Bool) -> [Target] {
    let detail = icons ? "当前图标" : ""
    return [
      instanceRow(generation, detail, bundle: "alpha", pid: 51),
      instanceRow(generation, detail),
      instanceRow(generation, detail, bundle: "beta", pid: 52),
    ]
  }
  let original = rows(10, icons: true)
  catalog.refreshBar(apps: { rows(10, icons: false) }, authorization: { .controls },
    retryDelay: .zero) { _ in original }
  await catalog.waitForRefresh()
  try #require(catalog.chooseBarSection(.always))
  #expect(catalog.filtered("").map(\.id) == [original[2].id, original[0].id])

  let apps = rows(20, icons: false)
  catalog.refreshBar(apps: { apps }, authorization: { .needsPermission }) { _ in
    Issue.record("撤回权限后不能扫描图标")
    return []
  }
  await catalog.waitForRefresh()
  #expect(!catalog.trusted && catalog.section == .always && catalog.rules == rules)
  #expect(catalog.filtered("").map(\.bundle) == ["beta", "alpha"])
  #expect(catalog.rows.allSatisfy { $0.appOnly && $0.launched == apps[0].launched })

  let fresh = rows(20, icons: true)
  let linked = instanceRow(20, "关联图标", bundle: "beta", pid: 52)
  catalog.refreshBar(apps: { apps }, authorization: { .controls }, retryDelay: .zero) { _ in
    fresh + [linked]
  }
  await catalog.waitForRefresh()
  #expect(catalog.trusted && catalog.section == .always && catalog.rules == rules)
  #expect(catalog.filtered("").map(\.id) == [fresh[2].id, linked.id, fresh[0].id])
  #expect(Set(original.map(\.id)).isDisjoint(with: catalog.rows.map(\.id)))
}
