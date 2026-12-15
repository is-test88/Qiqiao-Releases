import AppKit
import Testing

@testable import Qiqiao

private func sample(_ source: String, _ types: [NSPasteboard.PasteboardType], _ text: String = "内容")
  -> Clip
{
  Clip(
    parts: types.map { [$0.rawValue: Data(text.utf8)] }, title: text, source: source,
    size: text.utf8.count)
}
@Test func clipFiltersCombine() async {
  var entry = sample("文档", [.html, .png])
  entry.pinned = true
  let other = sample("浏览器", [.string], "https://example.com")
  let items = [other, entry]
  let index = ClipSearch()
  func result(_ criteria: ClipFilter, _ text: String) async -> [UUID] {
    let request = ClipRequest(generation: 0, text: text, criteria: criteria)
    let page = await index.page(request, entries: items)
    return page?.rows(for: request, entries: items).map(\.id) ?? []
  }
  for kind in [ClipKind.rich, .image, .multiple] {
    #expect(await result(ClipFilter(kind: kind, pinned: true, source: "文档"), "内容") == [entry.id])
  }
  #expect(await result(ClipFilter(kind: .url), "") == [other.id])
  #expect(await result(ClipFilter(kind: .url), "内容") == [])
  #expect(!ClipKind.url.includes(sample("访达", [.fileURL], "file:///tmp/example")))
}
@Test func calendarFilterBoundary() throws {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
  let now = try #require(
    calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 1)))
  for d in [0, 6, 7, 29, 30] {
    let date = try #require(calendar.date(byAdding: .day, value: -d, to: now))
    #expect(ClipAge.week.bounds(now: now, calendar: calendar)?.contains(date) == (d < 7))
    #expect(ClipAge.older.bounds(now: now, calendar: calendar)?.contains(date) == (d >= 30))
  }
}
@Test func batchProtectsNewAndStarred() {
  var history = History()
  _ = history.add(sample("应用", [.string]))
  var pinned = sample("其他", [.rtf])
  pinned.pinned = true
  let plan = ClipRemoval(history.entries + [pinned])
  #expect(plan.count == 1)
  #expect(!plan.contains(pinned))
  var starred = history.entries[0]
  starred.pinned = true
  #expect(!plan.contains(starred))
  _ = history.add(sample("应用", [.string]))
  #expect(!plan.contains(history.entries[0]))
  #expect(ClipRemoval([pinned], includePinned: true).contains(pinned))
}

@Test func clipMenuSelectionTracksVersionAcrossRefresh() async throws {
  let search = ClipSearch()
  let old = ["A", "B", "C"].map { sample("示例", [.string], $0) }
  let initial = ClipRequest(generation: 1, text: "")
  let previous = try #require(await search.page(initial, entries: old))
  let c = ClipVersion(old[2])
  #expect(previous.index(of: c, for: initial, entries: old) == 2)
  let fresh = [sample("示例", [.string], "N")] + old
  let current = ClipRequest(generation: 2, text: "")
  #expect(previous.index(of: c, for: current, entries: fresh) == nil)
  let page = try #require(await search.page(current, entries: fresh))
  let index = try #require(page.index(of: c, for: current, entries: fresh))
  let target = page.rows(for: current, entries: fresh)[index]
  #expect(index == 3 && target.id == old[2].id)
  let plan = ClipRemoval([target], includePinned: true)
  #expect(plan.contains(old[2]) && !plan.contains(old[1]))
  let filtered = ClipRequest(generation: 2, text: "B")
  let next = try #require(await search.page(filtered, entries: fresh))
  #expect(next.index(of: c, for: filtered, entries: fresh) == nil)
  var history = History()
  history.entries = fresh
  _ = history.add(sample("示例", [.string], "C"))
  #expect(history.entries.first?.id == target.id)
  #expect(!history.entries.contains(where: plan.contains))
  #expect(plan.detail(in: history.entries)?.contains("已变化") == true)
}

@Test func clipRemovalShowsOnlyOneCurrentExcerpt() {
  let a = sample("示例", [.string], "设计\n  草稿\t" + String(repeating: "甲", count: 60) + "末尾")
  let b = sample("示例", [.string], "下一条")
  let detail = ClipRemoval([a], includePinned: true).detail(in: [b, a]) ?? ""
  #expect(detail.hasPrefix("设计 草稿 ") && detail.contains("…"))
  #expect(!detail.contains("末尾") && !detail.contains("下一条"))
  #expect(ClipRemoval([a, b], includePinned: true).detail(in: [a, b]) == nil)
}
