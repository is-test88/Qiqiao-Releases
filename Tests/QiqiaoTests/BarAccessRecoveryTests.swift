import Foundation
import Testing

@testable import Qiqiao

private struct AccessSample {
  let rules = BarRules([
    "arrOfNormalHidden": ["计划 >>> plan"],
    "arrOfForEverHidden": ["私密 >>> secret"],
    "arrOfAlwaysDisplay": ["乙 >>> beta", "计划 >>> plan", "离线 >>> offline", "私密 >>> secret", "甲 >>> alpha"],
  ])

  func row(_ bundle: String, _ detail: String = "") -> Target {
    let identifiers: [String: Int32] = ["alpha": 101, "beta": 102, "secret": 103, "plan": 104]
    let pid = identifiers[bundle, default: 0]
    return Target(pid: pid, name: bundle, detail: detail, appOnly: detail.isEmpty, bundle: bundle)
  }

  var running: [Target] { [row("alpha"), row("secret"), row("plan"), row("beta")] }

  func icons(_ generation: String) -> [Target] {
    [row("alpha", generation), row("beta", generation + "1"), row("secret", generation),
     row("plan", generation), row("beta", generation + "2")]
  }
}

@MainActor @Test func barAccessRestoredUsesFreshIconsWithoutChangingSectionOrOrder() async {
  let sample = AccessSample()
  let catalog = Catalog()
  catalog.applyRules(sample.rules)
  var scans = 0
  func refresh(_ access: DesktopAccess, _ icons: [Target] = []) async {
    catalog.refreshBar(apps: { sample.running }, authorization: { access }, retryDelay: .zero) { _ in
      scans += 1
      return icons
    }
    await catalog.waitForRefresh()
    #expect(catalog.rules == sample.rules)
    #expect(!catalog.loading && !catalog.retrying && !catalog.groupUnavailable)
  }

  await refresh(.needsPermission)
  #expect(scans == 0)
  #expect(catalog.section == .ordinary)
  #expect(catalog.chooseBarSection(.always))
  #expect(catalog.filtered("").map(\.bundle) == ["beta", "alpha"])
  #expect(catalog.rows.allSatisfy { $0.appOnly })

  for generation in ["第一轮", "第二轮"] {
    let icons = sample.icons(generation)
    await refresh(.controls, icons)
    #expect(catalog.trusted && catalog.section == .always)
    let visible = catalog.filtered("")
    #expect(visible.map(\.bundle) == ["beta", "beta", "alpha"])
    #expect(visible.filter { !$0.appOnly }.map(\.id) == [icons[1].id, icons[4].id, icons[0].id])
    #expect(catalog.unavailableBarRules.map(\.bundle) == ["offline"])
    #expect(catalog.filtered("secret").isEmpty)

    await refresh(.needsPermission)
    #expect(!catalog.trusted && catalog.section == .always)
    #expect(catalog.filtered("").map(\.bundle) == ["beta", "alpha"])
    #expect(catalog.rows.allSatisfy { $0.appOnly })
    #expect(Set(icons.map(\.id)).isDisjoint(with: catalog.rows.map(\.id)))
    #expect(catalog.filtered(generation).isEmpty)
  }
  #expect(scans == 2)
}

@MainActor @Test func barScanCancelledByRevocationCannotPublishLateIcons() async {
  let sample = AccessSample()
  let catalog = Catalog()
  catalog.applyRules(sample.rules)
  var scans = 0
  let stale = sample.icons("已撤销")
  // Re-enter refresh before the old provider returns. Its original authorization
  // closure still grants access, so only cancellation prevents a stale write.
  catalog.refreshBar(apps: { sample.running }, authorization: { .controls }, retryDelay: .zero) { _ in
    scans += 1
    catalog.refreshBar(apps: { sample.running }, authorization: { .needsPermission }) { _ in
      Issue.record("撤权后不应发起扫描")
      return []
    }
    return stale
  }
  await catalog.waitForRefresh()
  #expect(scans == 1)
  #expect(catalog.access == .needsPermission)
  #expect(!catalog.loading && !catalog.retrying)
  #expect(catalog.rows.count == 5 && catalog.rows.allSatisfy { $0.appOnly })

  let fresh = sample.icons("新授权")
  catalog.refreshBar(apps: { sample.running }, authorization: { .controls }, retryDelay: .zero) { _ in
    scans += 1
    return fresh
  }
  await catalog.waitForRefresh()
  #expect(scans == 2)
  #expect(catalog.filtered("").map(\.id) == [fresh[3].id])
  #expect(Set(stale.map(\.id)).isDisjoint(with: catalog.rows.map(\.id)))
}

@MainActor @Test func barSandboxNeverProbesAXOrScansOnAuthorizationChanges() async {
  let sample = AccessSample()
  let catalog = Catalog()
  catalog.applyRules(sample.rules)
  var probes = 0
  var scans = 0
  func authorized(_ value: Bool) -> Bool {
    probes += 1
    return value
  }
  for granted in [false, true, false] {
    catalog.refreshBar(
      apps: { sample.running },
      authorization: { DesktopAccess.resolve(sandboxed: true, authorized: authorized(granted)) },
      retryDelay: .zero
    ) { _ in
      scans += 1
      return sample.icons("不应展示")
    }
    await catalog.waitForRefresh()
    #expect(catalog.access == .sandbox)
    #expect(catalog.rules == sample.rules)
    #expect(catalog.filtered("").map(\.bundle) == ["plan"])
    #expect(catalog.rows.allSatisfy { $0.appOnly })
  }
  #expect(probes == 0 && scans == 0)
}
