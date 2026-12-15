import Foundation
import Testing
@testable import Qiqiao

private typealias Index = WindowTabIndex<Int>
private var samples: [Index.Entry] { [
  .init(group: 10, tab: 1, title: "Draft", selected: false),
  .init(group: 10, tab: 2, title: "Draft", selected: true),
  .init(group: 20, tab: 3, title: "  ", selected: false),
] }

@Test func windowTabsKeepSameTitleSiblingsSeparateAfterReorder() throws {
  let id = UUID()
  let index = try #require(Index(window: id, values: samples))
  #expect(index.rows.map(\.group) == [1, 1, 2])
  #expect(index.rows.map(\.index) == [1, 2, 1])
  #expect(index.rows.map(\.selected) == [false, true, false])
  #expect(index.rows.last?.title == "标签页 1")
  #expect(index.rows.filter { $0.matches("  draFT ") }.count == 2)
  let choice = index.rows[1].id
  #expect(index.resolve(choice, window: id, current: samples.reversed())?.tab == 2)
  #expect(index.resolve(choice, window: UUID(), current: samples) == nil)
  #expect(index.resolve(UUID(), window: id, current: samples) == nil)
}

@Test func windowTabsRejectReplacementRenameRegroupAndDuplicate() throws {
  let id = UUID()
  let index = try #require(Index(window: id, values: samples))
  let choice = index.rows[0].id
  for entry: Index.Entry in [
    .init(group: 10, tab: 4, title: "Draft", selected: false),
    .init(group: 20, tab: 1, title: "Draft", selected: false),
    .init(group: 10, tab: 1, title: "Changed", selected: false),
  ] {
    #expect(index.resolve(choice, window: id, current: [entry]) == nil)
  }
  #expect(index.resolve(choice, window: id, current: samples + [samples[0]]) == nil)
  #expect(Index(window: id, values: samples + samples) == nil)
  #expect(Index(window: id, values: []) == nil)
}

@Test func windowTabsRejectTwoSelectionsInOneGroupEvenOnRefresh() throws {
  let id = UUID()
  let snapshot = try #require(Index(window: id, values: samples))
  let same = Index.Entry(group: 10, tab: 4, title: "Other", selected: true)
  let other = Index.Entry(group: 20, tab: 4, title: "Other", selected: true)
  #expect(Index(window: id, values: samples + [other]) != nil)
  #expect(Index(window: id, values: samples + [same]) == nil)
  #expect(snapshot.resolve(snapshot.rows[1].id, window: id, current: samples + [same]) == nil)
}

@Test func windowTabsRejectOldSnapshotAndExcessiveCount() throws {
  let id = UUID()
  let entries = (1...257).map { Index.Entry(group: 1, tab: $0, title: "项目", selected: false) }
  let first = try #require(Index(window: id, values: Array(entries.prefix(256))))
  let second = try #require(Index(window: id, values: Array(entries.prefix(256))))
  #expect(Index(window: id, values: entries) == nil)
  #expect(first.resolve(first.rows[0].id, window: id, current: entries) == nil)
  #expect(second.resolve(first.rows[0].id, window: id, current: Array(entries.prefix(256))) == nil)
}

@MainActor @Test func windowTabsDismissDuringLoadAndRejectAppOnly() async {
  let tabs = WindowTabs()
  let desktop = Desktop()
  let window = Target(pid: -1, name: "测试", detail: "", appOnly: false)
  tabs.show(window, desktop: desktop)
  #expect(tabs.busy)
  tabs.clear()
  tabs.show(Target(pid: -1, name: "测试", detail: "", appOnly: true), desktop: desktop)
  await Task.yield()
  #expect(tabs.target == nil && !tabs.busy && tabs.rows.isEmpty)
}
