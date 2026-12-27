import Foundation
import Testing

@testable import Qiqiao

private func timedTarget(
  _ pid: pid_t, _ launch: TimeInterval?, batch: UInt64? = nil,
  app: Bool = false, title: String = "同名窗口", minimized: Bool = false
) -> Target {
  var row = Target(
    pid: pid, name: "同名应用", detail: title, appOnly: app, bundle: "demo.app\(pid)",
    minimized: minimized, launched: launch.map { Date(timeIntervalSinceReferenceDate: $0) })
  row.discovery = batch
  return row
}

@Test func cycleTimeOrdersAppsByLaunchWithStableUnknownTimesLast() {
  let first = timedTarget(1, 100, app: true)
  let tie = timedTarget(2, 100, app: true)
  let last = timedTarget(3, 100.5, app: true)
  let missing = timedTarget(4, nil, app: true)
  let invalid = timedTarget(5, .nan, app: true)
  let future = timedTarget(6, .infinity, app: true)
  let past = timedTarget(7, -.infinity, app: true)
  let input = [missing, last, invalid, first, future, tie, past]
  let unknown = [missing, invalid, future, past]
  for order in [CycleOrder.newest, .oldest] {
    let known = order == .newest ? [last, first, tie] : [first, tie, last]
    let rows = order.sorted(input, priority: [7, 6, 5, 4, 2, 1, 3])
    #expect(rows.map(\.id) == (known + unknown).map(\.id))
    #expect(CycleOrder.resolve(order.rawValue) == order)
  }
}

@Test func cycleTimeOrdersWindowBatchesBeforeLaunchAndPreservesExactTies() {
  // The most recently observed window belongs to the oldest process.
  let early = timedTarget(1, 900, batch: 1)
  let late = timedTarget(2, 10, batch: .max)
  let a = timedTarget(3, 70, batch: 2)
  let b = timedTarget(4, 100, batch: 2)
  let twin = timedTarget(3, 70, batch: 2)
  let missing = timedTarget(5, nil, batch: 2)
  let invalid = timedTarget(6, .nan, batch: 2)
  let rows = [missing, a, late, invalid, b, early, twin]
  let priority: [pid_t] = [6, 5, 4, 3, 2, 1]
  let newest = CycleOrder.newest.sorted(rows, priority: priority)
  let oldest = CycleOrder.oldest.sorted(rows, priority: priority)
  #expect(newest.map(\.id) == [late, b, a, twin, missing, invalid, early].map(\.id))
  #expect(oldest.map(\.id) == [early, a, twin, b, missing, invalid, late].map(\.id))
}

@Test func cycleTimeOrdersObservedWindowsAheadOfApplicationFallbacksInBothDirections() {
  let first = timedTarget(1, nil, batch: 10)
  let last = timedTarget(2, nil, batch: 11)
  let older = timedTarget(3, 1, app: true)
  let newer = timedTarget(4, 999, app: true)
  let unknown = timedTarget(5, nil, app: true)
  let rows = [unknown, newer, first, older, last]
  let newest = CycleOrder.newest.sorted(rows, priority: [])
  let oldest = CycleOrder.oldest.sorted(rows, priority: [])
  #expect(newest.map(\.id) == [last, first, newer, older, unknown].map(\.id))
  #expect(oldest.map(\.id) == [first, last, older, newer, unknown].map(\.id))
}

@Test func cycleTimeOrderGroupsFilteredWindowsAndAnchorsTheOriginalForegroundRow() throws {
  let active = timedTarget(1, 10, batch: 2, title: "方案")
  let newer = timedTarget(1, 10, batch: 5, title: "方案")
  let other = timedTarget(2, 20, batch: 3, title: "方案")
  let note = timedTarget(1, 10, batch: 4, title: "笔记")
  let excluded = timedTarget(3, 30, batch: 6, title: "私密方案")
  let minimized = timedTarget(4, 40, batch: 1, title: "方案", minimized: true)
  var rules = CycleRules()
  try rules.add(CycleRule(bundle: "", name: "", title: "私密"))
  for order in [CycleOrder.newest, .oldest] {
    var list = CycleList(capacity: 2)
    let descending = order == .newest
    list.move(descending ? -1 : 1)
    list.freeze(
      [active, excluded, other, note, minimized, newer], order: [3, 4, 2, 1],
      sorting: order, active: active.pid, rules: rules, scope: .excludeMinimized, grouped: true)
    let expected = descending ? [newer, note, active, other] : [active, note, newer, other]
    #expect(list.rows.map(\.id) == expected.map(\.id))
    #expect(list.current?.id == note.id)
    list.move(descending ? 1 : -1)
    #expect(list.current?.id == active.id)
    list.edit(.type("案"))
    #expect(list.rows.map(\.id) == expected.filter { $0.id != note.id }.map(\.id))
    #expect(list.current?.id == active.id)
    #expect(list.visible.contains { $0.id == active.id })
    #expect(list.groupPosition(for: active.id)?.index == (descending ? 2 : 1))
    #expect(list.groupPosition(for: active.id)?.count == 2)
    list.edit(.group(1))
    #expect(list.current?.id == other.id)
    list.edit(.erase)
    #expect(list.rows.map(\.id) == expected.map(\.id))
    #expect(list.current?.id == other.id)
  }
}

@Test func cycleTimeOrderSurvivesApplicationProjectionAndReverseTraversal() throws {
  let apps = [
    timedTarget(11, nil, app: true), timedTarget(22, 20, app: true),
    timedTarget(33, 10, app: true), timedTarget(44, 30, app: true),
  ]
  let projected = DesktopAccess.applications(apps, windows: [])
  #expect(projected.map(\.launched) == apps.map(\.launched))
  for order in [CycleOrder.newest, .oldest] {
    let expected: [pid_t] = order == .newest ? [44, 22, 33, 11] : [33, 22, 44, 11]
    for step in [-1, 1] {
      var list = CycleList(capacity: 2)
      list.move(step)
      list.freeze(projected, order: [11, 33], sorting: order, active: 22)
      #expect(list.rows.map(\.pid) == expected)
      #expect(list.current?.pid == expected[1 + step])
      #expect(list.visible.contains { $0.pid == list.current?.pid })
    }
    #expect(order.label(applications: true).contains("启动时间"))
    #expect(order.label(applications: false).contains("首次发现"))
    let direction = order == .newest ? "新到旧" : "旧到新"
    for applications in [true, false] {
      #expect(order.label(applications: applications).contains(direction))
    }
  }
}
