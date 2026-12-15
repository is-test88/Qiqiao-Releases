import Foundation
import Testing

@testable import Qiqiao

private func groupedWindow(_ pid: pid_t, _ bundle: String, _ title: String = "同名文档",
  minimized: Bool = false) -> Target {
  Target(pid: pid, name: "同名应用", detail: title, appOnly: false, bundle: bundle,
    minimized: minimized, fullScreen: false)
}

@Test func cycleGroupingUsesBundleOrPIDAndPreservesIdenticalWindows() {
  let a = groupedWindow(10, "Demo.Editor")
  let b = groupedWindow(11, "")
  let c = groupedWindow(12, "demo.other")
  let d = groupedWindow(13, "demo.EDITOR")
  let e = groupedWindow(14, "")
  let f = groupedWindow(11, "")
  let g = groupedWindow(10, "Demo.Editor")
  let input = [a, b, c, d, e, f, g]
  var plain = CycleList()
  plain.freeze(input, order: [])
  #expect(plain.rows.map(\.id) == input.map(\.id))
  #expect(input.allSatisfy { plain.groupPosition(for: $0.id) == nil })

  var list = CycleList()
  list.freeze(input, order: [], grouped: true)
  #expect(list.rows.map(\.id) == [a, d, g, b, f, c, e].map(\.id))
  for group in [[a, d, g], [b, f]] {
    for (index, row) in group.enumerated() {
      let position = list.groupPosition(for: row.id)
      #expect(position?.index == index + 1)
      #expect(position?.count == group.count)
    }
  }
  #expect(list.groupPosition(for: c.id) == nil)
  #expect(list.groupPosition(for: e.id) == nil)
  #expect(list.groupPosition(for: UUID()) == nil)
}

@Test func cycleGroupingFollowsSortedOrderAndKeepsActiveWindowIdentity() {
  let active = groupedWindow(10, "demo.a", "D")
  let second = groupedWindow(20, "demo.b", "C")
  let first = groupedWindow(21, "demo.b", "A")
  let earlier = groupedWindow(10, "demo.a", "B")
  let input = [active, second, first, earlier]
  var list = CycleList()
  list.move(-1)
  list.freeze(input, order: [], sorting: .title, active: active.pid, grouped: true)
  #expect(list.rows.map(\.id) == [first, second, earlier, active].map(\.id))
  #expect(list.current?.id == earlier.id)
  list.move(1)
  #expect(list.current?.id == active.id)
  list.freeze([first], order: [], grouped: false)
  #expect(list.current?.id == active.id)
  #expect(list.groupPosition(for: active.id)?.index == 2)

  var recent = CycleList()
  recent.freeze(input, order: [20, 10, 21], sorting: .recent, grouped: true)
  #expect(recent.rows.map(\.id) == [second, first, active, earlier].map(\.id))
}

@Test func cycleGroupingFiltersBeforeRankingAndRecountsSearchMatches() throws {
  let excluded = groupedWindow(1, "demo.a", "私密")
  let minimized = groupedWindow(3, "demo.c", "最小化", minimized: true)
  let first = groupedWindow(2, "demo.b", "其他")
  let a = groupedWindow(1, "demo.a", "版本一")
  let c = groupedWindow(3, "demo.c", "版本二")
  let b = groupedWindow(1, "demo.a", "版本三")
  let removed = groupedWindow(1, "demo.a", "草稿")
  var rules = CycleRules()
  try rules.add(CycleRule(bundle: "", name: "", title: "私密"))
  var list = CycleList()
  list.freeze([excluded, minimized, first, removed, a, c, b], order: [],
    rules: rules, scope: .excludeMinimized, grouped: true)
  #expect(list.rows.map(\.id) == [first, removed, a, b, c].map(\.id))
  #expect(list.groupPosition(for: excluded.id) == nil)
  #expect(list.groupPosition(for: minimized.id) == nil)
  list.move(3)
  #expect(list.current?.id == b.id)
  list.edit(.type("版"))
  #expect(list.rows.map(\.id) == [a.id, b.id, c.id])
  #expect(list.current?.id == b.id)
  #expect(list.groupPosition(for: b.id)?.index == 2)
  #expect(list.groupPosition(for: b.id)?.count == 2)
  #expect(list.groupPosition(for: removed.id) == nil)
  list.edit(.group(1))
  #expect(list.current?.id == c.id)
  list.edit(.type("本三"))
  #expect(list.current?.id == b.id)
  #expect(list.groupPosition(for: b.id) == nil)
  list.edit(.type("无"))
  list.edit(.group(-1))
  #expect(list.rows.isEmpty && list.current == nil)
  for _ in 0..<4 { list.edit(.erase) }
  #expect(list.rows.map(\.id) == [first, removed, a, b, c].map(\.id))
  #expect(list.groupPosition(for: b.id)?.count == 3)
  list.edit(.type("私密"))
  #expect(list.rows.isEmpty)
}

@Test func cycleGroupNavigationWrapsToFirstWindowAcrossPages() {
  let first = (0..<6).map { _ in groupedWindow(1, "demo.one") }
  let second = (0..<3).map { _ in groupedWindow(2, "demo.two") }
  let last = groupedWindow(3, "demo.last")
  for capacity in [1, 2, 5] {
    var list = CycleList(capacity: capacity)
    list.freeze(first + second + [last], order: [], grouped: true)
    list.move(4)
    #expect(list.groupPosition(for: first[4].id)?.count == first.count)
    for (direction, target) in [(1, second[0]), (1, last), (1, first[0]), (-1, last), (-1, second[0])] {
      list.edit(.group(direction))
      #expect(list.current?.id == target.id)
      #expect(list.visible.contains { $0.id == target.id })
    }
    list.move(2)
    list.edit(.group(-1))
    #expect(list.current?.id == first[0].id)
  }

  var single = CycleList(capacity: 2)
  single.freeze(first, order: [], grouped: true)
  single.move(4)
  let page = single.visible.map(\.id)
  for step in [-1, 1] {
    single.edit(.group(step))
    #expect(single.current?.id == first[4].id)
    #expect(single.visible.map(\.id) == page)
  }
}

@Test func cycleGroupingMaintainsOrderAcrossManyOwnersAndSearches() {
  let rows = (0..<1000).map { index in
    groupedWindow(pid_t(index + 1), "app.\(index % 37)", index.isMultiple(of: 3) ? "今日" : "昨日")
  }
  var list = CycleList(capacity: 1)
  list.freeze(rows, order: [], grouped: true)
  let baseline = (0..<37).flatMap { owner in rows.filter { $0.bundle == "app.\(owner)" } }
  #expect(list.rows.map(\.id) == baseline.map(\.id))
  for iteration in 0..<20 {
    let query = iteration.isMultiple(of: 2) ? "今" : "昨"
    list.edit(.type(query))
    let expected = baseline.filter { $0.detail.hasPrefix(query) }
    #expect(list.rows.map(\.id) == expected.map(\.id))
    let start = list.current?.bundle
    var owners = Set<String>()
    for _ in 0..<37 {
      list.edit(.group(iteration.isMultiple(of: 2) ? 1 : -1))
      guard let selected = list.current else { Issue.record("丢失分组选中项"); return }
      owners.insert(selected.bundle)
      #expect(list.groupPosition(for: selected.id)?.index == 1)
      #expect(list.visible.first?.id == selected.id)
    }
    #expect(owners.count == 37 && list.current?.bundle == start)
    list.edit(.erase)
  }
}
