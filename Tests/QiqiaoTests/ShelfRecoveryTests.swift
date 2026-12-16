import Foundation
import Testing

@testable import Qiqiao

@Test func shelfReopensChosenPageWithoutDisturbingMoreRecentClosures() throws {
  var deck = ShelfDeck()
  let missing = URL(fileURLWithPath: "/synthetic/missing.pdf")
  let first = deck.selected
  try deck.edit(name: "报表", pinned: false, list: true, color: 3)
  deck.shelf = Shelf(urls: [missing], missing: [missing])
  try deck.close()
  let second = deck.selected
  try deck.edit(name: "报表", pinned: false, list: false, color: 0)
  try deck.close()
  let third = deck.selected
  try deck.close()
  #expect(deck.recentlyClosed.map(\.id) == [third, second, first])
  #expect(deck.recentlyClosed.map(\.count) == [0, 0, 1])
  try deck.reopen(first)
  #expect(deck.selected == first && deck.current.name == "报表")
  #expect(deck.shelf.missing == [missing] && deck.current.color == 3 && deck.current.list == true)
  #expect(deck.recentlyClosed.map(\.id) == [third, second])
  try deck.reopen()
  #expect(deck.selected == third)
  try deck.reopen(second)
  #expect(deck.current.name == "报表 2" && !deck.canReopen)
}

@Test func expiredShelfMenuChoiceNeverReopensADifferentPage() throws {
  var deck = ShelfDeck()
  let expired = deck.selected
  for _ in 0..<6 { try deck.close() }
  let history = deck.recentlyClosed
  let selected = deck.selected
  #expect(history.count == 5)
  #expect(throws: ShelfDeck.Failure.unavailable) { try deck.reopen(expired) }
  #expect(deck.recentlyClosed == history && deck.selected == selected)
  for _ in 1..<ShelfDeck.maxPages { try deck.create() }
  let last = try #require(history.first)
  #expect(throws: ShelfDeck.Failure.limit) { try deck.reopen(last.id) }
  #expect(deck.recentlyClosed == history)
}

@Test @MainActor func shelfRetrySupersedesThePreviousDropMessage() async throws {
  let hover = ShelfHover()
  hover.report("没有新增文件")
  let refusal = try #require(hover.reset)
  hover.sent("已加入 1 项")
  let success = try #require(hover.reset)
  await refusal.value
  #expect(refusal.isCancelled && hover.feedback == "已加入 1 项")
  hover.report("拖放目标已变化，请重试")
  await success.value
  #expect(success.isCancelled && hover.feedback == "拖放目标已变化，请重试")
  hover.clearFeedback()
  #expect(hover.feedback.isEmpty && hover.reset == nil)
  hover.sent("已送出 1 项")
  await hover.reset?.value
  #expect(hover.feedback.isEmpty)
}
