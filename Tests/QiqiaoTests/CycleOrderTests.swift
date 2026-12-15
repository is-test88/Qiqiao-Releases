import Foundation
import Testing

@testable import Qiqiao

private func cycleApps() -> [Target] {
  [
    Target(pid: 9, name: "Z", detail: "1 个可见窗口", appOnly: true),
    Target(pid: 2, name: "App 2", detail: "9 个可见窗口", appOnly: true),
    Target(pid: 1, name: "App 10", detail: "2 个可见窗口", appOnly: true),
  ]
}

@Test func cycleOrderDefaultAndUnknownPreserveStablePriority() {
  let apps = cycleApps()
  #expect(CycleOrder.resolve(nil) == .front)
  #expect(CycleOrder.resolve("unknown") == .front)
  #expect(CycleOrder.front.sorted(apps, priority: [1, 1, 9]).map(\.pid) == [1, 9, 2])
  #expect(CycleOrder.front.sorted(apps, priority: []).map(\.pid) == [9, 2, 1])
}

@Test func cycleOrdersAppNamesNaturallyAndIgnoresStatusText() {
  let apps = cycleApps()
  for sorting in [CycleOrder.name, .title] {
    #expect(sorting.sorted(apps, priority: [9]).map(\.pid) == [2, 1, 9])
    var list = CycleList()
    list.move(1)
    list.freeze(apps, order: [], sorting: sorting, active: 1)
    #expect(list.current?.pid == 9)
    list.freeze(apps, order: [1, 9])
    #expect(list.rows.map(\.pid) == [2, 1, 9])
    list.move(-2)
    #expect(list.current?.pid == 2)
  }
}

@Test func cycleNameGroupingAndTitleOrderUseWindowIdentity() {
  let a = Target(pid: 1, name: "A", detail: "Z", appOnly: false)
  let b = Target(pid: 2, name: "B", detail: "B", appOnly: false)
  let c = Target(pid: 1, name: "A", detail: "A", appOnly: false)
  let rows = [a, b, c]
  #expect(CycleOrder.name.sorted(rows, priority: []).map(\.id) == [c.id, a.id, b.id])
  var list = CycleList()
  list.move(-1)
  list.freeze(rows, order: [], sorting: .title, active: 1)
  #expect(list.rows.map(\.id) == [c.id, b.id, a.id])
  #expect(list.current?.id == b.id)
}

@Test func cycleRecencyRemovesExitedProcessesAndFallsBackToVisibleOrder() {
  var recency = CycleRecency()
  for pid: pid_t in [1, 9, 2, 9] { recency.update(pid, active: true) }
  #expect(recency.ids == [9, 2, 1])
  recency.update(2, active: false)
  #expect(recency.ids == [9, 1])
  let sorted = CycleOrder.recent.sorted(cycleApps(), priority: [1] + recency.ids + [2, 9])
  #expect(sorted.map(\.pid) == [1, 9, 2])
}

@Test func cycleSortDoesNotReanchorPendingSearchOrSkipFirstWhenInactive() {
  for query in ["", "App"] {
    var list = CycleList()
    list.move(1)
    if !query.isEmpty { list.edit(.type(query)) }
    list.freeze(cycleApps(), order: [], sorting: .name, active: query.isEmpty ? nil : 1)
    #expect(list.current?.pid == 2)
  }
}
