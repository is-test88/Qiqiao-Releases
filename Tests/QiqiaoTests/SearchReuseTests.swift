import Foundation
import Testing

@testable import Qiqiao

// Midnight UTC, 2001-01-01. Never depend on the machine's date or time zone.
private func reuseDate(_ seconds: Int) -> Date {
  Date(timeIntervalSinceReferenceDate: Double(seconds))
}

private func reuseCalendar(_ hours: Int = 0) throws -> Calendar {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = try #require(TimeZone(secondsFromGMT: hours * 3600))
  return calendar
}

private func reuseClip(
  _ title: String, _ seconds: Int, source: String = "Notes", board: UUID? = nil,
  type: String = "public.utf8-plain-text"
) -> Clip {
  let body = Data(title.utf8)
  return Clip(
    created: reuseDate(seconds), parts: [[type: body]], title: title, source: source,
    size: body.count, pinned: board != nil, boardID: board)
}

@discardableResult
private func verifyReuse(
  _ search: ClipSearch, _ entries: [Clip], _ request: ClipRequest, _ expected: [Int]
) async throws -> ClipPage {
  let found = await search.page(request, entries: entries)
  let page = try #require(found)
  #expect(page.request == request)
  #expect(page.sources == Set(entries.map(\.source)).sorted())
  #expect(page.removable == expected.filter { !entries[$0].pinned }.count)
  try #require(page.offsets == expected)
  #expect(page.rows(for: request, entries: entries).map(\.id) == expected.map { entries[$0].id })
  return page
}

@Test func searchReuseSeparatesDayZoneAndClockRevision() async throws {
  let search = ClipSearch()
  let entries = [
    reuseClip("delta before", -1), reuseClip("delta midnight", 0),
    reuseClip("delta evening", 16 * 3600), reuseClip("delta tomorrow", 86400),
  ]
  let utc = try reuseCalendar()
  let east = try reuseCalendar(8)
  func today(_ seconds: Int, _ calendar: Calendar, _ revision: Int) -> ClipRequest {
    ClipRequest(
      generation: 2, text: "delta", criteria: ClipFilter(age: .today),
      now: reuseDate(seconds), calendar: calendar, clockRevision: revision)
  }
  let initial = today(43200, utc, 0)
  let revised = today(43200, utc, 1)
  let page = try await verifyReuse(search, entries, initial, [1, 2])
  try await verifyReuse(search, entries, initial, [1, 2])
  let fresh = try await verifyReuse(search, entries, revised, [1, 2])
  #expect(page.rows(for: revised, entries: entries).isEmpty)
  #expect(fresh.rows(for: initial, entries: entries).isEmpty)
  try await verifyReuse(search, entries, today(43200, east, 1), [0, 1])
  try await verifyReuse(search, entries, today(86400, utc, 1), [3])
  try await verifyReuse(search, entries, revised, [1, 2])
}

@Test func searchReuseKeepsPrefixHitsIndependentOfBoardAndPinFilters() async throws {
  let search = ClipSearch()
  let calendar = try reuseCalendar()
  let a = UUID()
  let b = UUID()
  let entries = [
    reuseClip("cafe red", 0), reuseClip("Café red", 1, source: "Studio", board: a),
    reuseClip("cafe blue", 2, board: b), reuseClip("unrelated", 3, source: "Mail"),
    reuseClip("cafe red", 4, source: "Studio", type: "public.png"),
  ]
  func query(_ text: String, _ filter: ClipFilter = ClipFilter()) -> ClipRequest {
    ClipRequest(
      generation: 5, text: text, criteria: filter, now: reuseDate(43200), calendar: calendar)
  }
  let boardA = query("cafe", ClipFilter(boardID: a))
  let boardB = query("cafe", ClipFilter(boardID: b))
  let old = try await verifyReuse(search, entries, boardA, [1])
  try await verifyReuse(search, entries, boardB, [2])
  #expect(old.rows(for: boardB, entries: entries).isEmpty)
  try await verifyReuse(search, entries, query("cafe", ClipFilter(pinned: true)), [1, 2])
  try await verifyReuse(search, entries, query("ＣＡＦÉ"), [1, 2, 0, 4])
  try await verifyReuse(search, entries, query("cafe red", ClipFilter(source: "Studio")), [1, 4])
  try await verifyReuse(search, entries, query("cafe red", ClipFilter(kind: .image)), [4])
  try await verifyReuse(search, entries, query("cafe red", ClipFilter(kind: .text)), [1, 0])
  try await verifyReuse(search, entries, query("cafe red", ClipFilter(boardID: b)), [])
  try await verifyReuse(search, entries, query("cafe blue"), [2])
  try await verifyReuse(search, entries, query("", ClipFilter(boardID: b)), [2])
  try await verifyReuse(search, entries, query(""), [1, 2, 0, 3, 4])
  try await verifyReuse(search, entries, query("", ClipFilter(pinned: true)), [1, 2])
  try await verifyReuse(search, entries, query("cafe"), [1, 2, 0, 4])
  try await verifyReuse(search, entries, boardA, [1])
}

@Test func searchReuseDropsPositionsOnSameCountReplacement() async throws {
  let search = ClipSearch()
  let calendar = try reuseCalendar()
  let board = UUID()
  let before = [reuseClip("abc", 0), reuseClip("other", 1, board: board)]
  let after = [
    reuseClip("other", 2, source: "Text"), reuseClip("abc", 3, source: "Text", board: board),
  ]
  func query(_ generation: Int, _ text: String) -> ClipRequest {
    ClipRequest(generation: generation, text: text, now: reuseDate(43200), calendar: calendar)
  }
  let first = try await verifyReuse(search, before, query(7, "ab"), [0])
  try await verifyReuse(search, before, query(7, "abc"), [0])
  try await verifyReuse(search, before, query(7, ""), [1, 0])
  try await verifyReuse(search, after, query(8, "ab"), [1])
  try await verifyReuse(search, after, query(8, "abc"), [1])
  try await verifyReuse(search, after, query(8, ""), [1, 0])
  #expect(first.rows(for: query(8, "ab"), entries: after).isEmpty)
  for word in ["", "ab", "abc"] {
    #expect(await search.page(query(7, word), entries: before) == nil)
  }
  try await verifyReuse(search, after, query(8, "abc"), [1])
}
