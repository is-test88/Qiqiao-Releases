import Foundation
import Testing

@testable import Qiqiao

private let partialRules = BarRules([
  "arrOfNormalHidden": ["A >>> example.a", "B >>> example.b"],
  "arrOfForEverHidden": ["C >>> example.c"],
])

private enum PartialOwner: Int32 {
  case a = 101, b, c

  func row(app: Bool = false) -> Target {
    let label = String(describing: self)
    return Target(
      pid: rawValue, name: label, detail: app ? "应用" : "图标", appOnly: app,
      bundle: "example." + label)
  }
}

@MainActor @Test func barPartialRetryReplacesEveryHandleEvenWhenGroupTotalIsStable() async {
  let catalog = Catalog()
  catalog.applyRules(partialRules)
  let a = PartialOwner.a
  let b = PartialOwner.b
  let running = [a.row(app: true), b.row(app: true)]
  let original = [a.row(), a.row(), b.row()]
  let partial = [a.row(), b.row(), b.row()]
  let restored = [a.row(), a.row(), b.row(), b.row()]
  var calls = 0
  catalog.refreshBar(apps: { running }, authorization: { .controls }, retryDelay: .zero) { _ in
    calls += 1
    return original
  }
  await catalog.waitForRefresh()
  #expect(calls == 1)
  catalog.refreshBar(apps: { running }, authorization: { .controls }, retryDelay: .zero) { _ in
    calls += 1
    return calls == 2 ? partial : restored
  }
  await catalog.waitForRefresh()
  #expect(calls == 3)
  #expect(catalog.rows.filter { !$0.appOnly }.map(\.id) == restored.map(\.id))
  #expect(!catalog.groupUnavailable && !catalog.loading && !catalog.retrying)
}

@MainActor @Test func barPartialRetryStopsAfterOneRescanEvenIfCountFallsAgain() async {
  let catalog = Catalog()
  let a = PartialOwner.a
  let running = [a.row(app: true)]
  let final = a.row()
  var calls = 0
  for _ in 0..<2 {
    catalog.refreshBar(apps: { running }, authorization: { .controls }, retryDelay: .zero) { _ in
      calls += 1
      switch calls {
      case 1: return [a.row(), a.row(), a.row()]
      case 2: return [a.row(), a.row()]
      default: return [final]
      }
    }
    await catalog.waitForRefresh()
  }
  #expect(calls == 3)
  #expect(catalog.rows.map(\.id) == [final.id])
  #expect(!catalog.groupUnavailable && !catalog.loading && !catalog.retrying)
}

@Test func barPartialRetryUsesLastConfirmedCountAfterCooldown() {
  var cache = BarRecovery()
  let a = PartialOwner.a
  let running = [a.row(app: true)]
  func scan(_ count: Int) {
    _ = cache.finish(rules: BarRules(), live: (0..<count).map { _ in a.row() }, running: running)
  }
  scan(3)
  scan(2)
  let first = cache.reserveRetry(at: .seconds(1))
  #expect(first)
  scan(1)  // Result of the single automatic rescan.
  scan(1)  // Same count on a later manual refresh, outside the cooldown.
  let stable = cache.reserveRetry(at: .seconds(40))
  #expect(!stable)
  scan(2)
  scan(1)
  let droppedAgain = cache.reserveRetry(at: .seconds(41))
  #expect(droppedAgain)
}

@Test func barNeverSeenOwnerDoesNotTriggerPartialRetry() {
  var cache = BarRecovery()
  let a = PartialOwner.a
  let b = PartialOwner.b
  let running = [a.row(app: true), b.row(app: true)]
  for tick in [1, 40] {
    let rows = cache.finish(rules: partialRules, live: [a.row()], running: running)
    #expect(rows.contains { $0.pid == b.rawValue && $0.appOnly })
    let reserved = cache.reserveRetry(at: .seconds(tick))
    #expect(!reserved)
  }
}

@Test func barPartialRetryCooldownIsIndependentAcrossSections() {
  var cache = BarRecovery()
  let a = PartialOwner.a
  let c = PartialOwner.c
  let running = [a.row(app: true), c.row(app: true)]
  func scan(_ icons: [Target]) {
    _ = cache.finish(rules: partialRules, live: icons, running: running)
  }
  scan([a.row(), a.row(), c.row(), c.row()])
  scan([a.row(), c.row(), c.row()])
  let ordinary = cache.reserveRetry(at: .seconds(1))
  #expect(ordinary)
  scan([a.row(), a.row(), c.row(), c.row()])
  scan([a.row(), c.row(), c.row()])
  let repeated = cache.reserveRetry(at: .seconds(2))
  #expect(!repeated)
  scan([a.row(), a.row(), c.row()])
  let hidden = cache.reserveRetry(at: .seconds(3))
  #expect(hidden)
}
