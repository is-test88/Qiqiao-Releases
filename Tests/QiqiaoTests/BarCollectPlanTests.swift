import Foundation
import Testing

@testable import Qiqiao

@MainActor private func collectCatalog() -> Catalog {
  let catalog = Catalog()
  let rules = BarRules([
    "arrOfNormalHidden": ["普通 >>> normal"],
    "arrOfForEverHidden": ["私密 >>> secret"],
    "arrOfAlwaysDisplay": ["离线 >>> offline", "甲 >>> alpha", "重复 >>> alpha"],
  ])
  catalog.barLibrary.change { _ = $0.add(name: "演示", rules: rules) }
  catalog.applyRules(rules)
  let rows = ["alpha", "beta", "secret", "normal"].enumerated().map {
    Target(pid: pid_t($0.offset + 1), name: $0.element, detail: "", appOnly: true, bundle: $0.element)
  }
  catalog.refreshBar(apps: { rows }, authorization: { .sandbox }) { _ in [] }
  catalog.access = .controls
  catalog.rows = rows.map { Target(pid: $0.pid, name: $0.name, detail: "图标", appOnly: false, bundle: $0.bundle) }
  return catalog
}

@MainActor @Test func barCollectPlanIsOneShotAndOnlyMovesNewIcons() throws {
  let c = collectCatalog()
  let original = c.rules
  let plan = try #require(BarCollectPlan(c))
  #expect(plan.rows.map(\.bundle) == ["beta"])
  #expect(plan.iconCount == 1 && !plan.saved)
  c.collectionPlan = plan
  #expect(try plan.apply(to: c, running: { _ in true }))
  let current = try #require(c.barLibrary.layouts.selected?.rules)
  #expect(current.normal == ["normal", "beta"])
  #expect(current.hidden == original.hidden)
  #expect(current.always == ["offline", "alpha"])
  #expect(try !plan.apply(to: c, running: { _ in true }))
  c.barLibrary.undo()
  #expect(c.barLibrary.layouts.selected?.rules == original)
}

@MainActor @Test func barCollectPlanRejectsStaleOrCancelledConfirmation() throws {
  for event in ["page", "cancel", "access", "disappeared", "refresh", "undo", "dismiss", "busy"] {
    let c = collectCatalog()
    let plan = try #require(BarCollectPlan(c))
    c.collectionPlan = plan
    switch event {
    case "page": c.section = .always
    case "cancel": c.collectionPlan = nil
    case "access": c.access = .needsPermission
    case "refresh": c.rows.removeAll { $0.bundle == "beta" }
    case "undo":
      c.barLibrary.change { _ = $0.add(name: "临时", rules: BarRules()) }
      c.barLibrary.undo()
    case "dismiss": c.clear()
    case "busy": c.loading = true
    default: break
    }
    let revision = c.barLibrary.revision
    let applied = try plan.apply(to: c) { event != "disappeared" || $0.bundle != "beta" }
    #expect(!applied, "unexpected commit after \(event)")
    #expect(c.barLibrary.revision == revision)
    #expect(c.collectionPlan == nil)
  }
}

@MainActor @Test func barCollectPlanCountsIconsWithoutDuplicatingApplications() throws {
  let c = collectCatalog()
  c.rows = ["beta", "BETA", "secret", "normal"].map {
    Target(pid: 1, name: $0, detail: "", appOnly: false, bundle: $0)
  }
  let plan = try #require(BarCollectPlan(c))
  #expect(plan.iconCount == 2 && plan.rows.count == 1)
  c.rows.removeAll()
  #expect(BarCollectPlan(c) == nil)
}
