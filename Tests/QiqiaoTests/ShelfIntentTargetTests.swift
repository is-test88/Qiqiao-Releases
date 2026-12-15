import Foundation
import Testing

@testable import Qiqiao

@Test func shelfIntentResolvesOpenPagesWithoutChangingFocus() throws {
  var deck = ShelfDeck()
  let first = deck.selected
  let work = try ShelfIntentTarget.create("  项目 A  ", in: &deck)
  #expect(work == deck.selected && deck.current.name == "项目 A")
  try deck.select(first)
  let revision = deck.fileRevision
  #expect(try ShelfIntentTarget.current.resolve(in: deck) == .page(first))
  #expect(try ShelfIntentTarget.new.resolve(in: deck) == .new)
  #expect(try ShelfIntentTarget.named("\n项目 a\t").resolve(in: deck) == .page(work))
  #expect(throws: ShelfDeck.Failure.name) { try ShelfIntentTarget.named(" \n").resolve(in: deck) }
  #expect(throws: ShelfDeck.Failure.unavailable) {
    try ShelfIntentTarget.named("项目").resolve(in: deck)
  }
  #expect(deck.pages.map(\.id) == [first, work] && deck.selected == first)
  #expect(deck.fileRevision == revision)
  try deck.select(work)
  try deck.close()
  #expect(throws: ShelfDeck.Failure.unavailable) {
    try ShelfIntentTarget.named("项目 A").resolve(in: deck)
  }
  #expect(deck.canReopen && deck.selected == first && deck.pages.count == 1)
}

@Test func shelfIntentBlankNamesUseDeckNumberingAndRespectClosedPages() throws {
  var deck = ShelfDeck()
  let second = try ShelfIntentTarget.create(nil, in: &deck)
  #expect(deck.current.name == "暂存架 2" && deck.selected == second)
  try deck.close()
  let third = try ShelfIntentTarget.create("", in: &deck)
  #expect(deck.current.name == "暂存架 3" && deck.selected == third)
  let fourth = try ShelfIntentTarget.create(" \t\n", in: &deck)
  #expect(deck.current.name == "暂存架 4" && deck.selected == fourth)
  try deck.reopen()
  #expect(deck.selected == second && deck.current.name == "暂存架 2")
}

@Test func shelfIntentFailedCreationKeepsSelectionFilesAndUndoHistory() throws {
  var deck = ShelfDeck()
  let first = deck.selected
  let work = try ShelfIntentTarget.create("Work", in: &deck)
  let file = URL(fileURLWithPath: "/synthetic/intent.txt", isDirectory: false)
  deck.shelf = Shelf(urls: [file])
  try deck.transfer([file], to: first, copy: false)
  let revision = deck.fileRevision
  #expect(throws: ShelfDeck.Failure.duplicate) {
    try ShelfIntentTarget.create("  wOrK  ", in: &deck)
  }
  for invalid in ["a\nb", String(repeating: "字", count: 33), "a" + String(repeating: "\u{301}", count: 130)] {
    #expect(throws: ShelfDeck.Failure.name) { try ShelfIntentTarget.create(invalid, in: &deck) }
  }
  #expect(deck.pages.map(\.id) == [first, work] && deck.selected == work)
  #expect(deck.pages[0].shelf.urls == [file] && deck.shelf.urls.isEmpty)
  #expect(deck.fileRevision == revision && deck.canUndo)
  try deck.undo()
  #expect(deck.shelf.urls == [file] && deck.pages[0].shelf.urls.isEmpty)
}

@Test func shelfIntentFullDeckStillAllowsExistingDestinations() throws {
  var deck = ShelfDeck()
  let first = deck.selected
  for _ in 1..<ShelfDeck.maxPages { try deck.create() }
  let ids = deck.pages.map(\.id)
  let selected = deck.selected
  #expect(throws: ShelfDeck.Failure.limit) { try ShelfIntentTarget.new.resolve(in: deck) }
  #expect(throws: ShelfDeck.Failure.limit) { try ShelfIntentTarget.create(nil, in: &deck) }
  #expect(throws: ShelfDeck.Failure.limit) { try ShelfIntentTarget.create("更多", in: &deck) }
  #expect(try ShelfIntentTarget.current.resolve(in: deck) == .page(selected))
  #expect(try ShelfIntentTarget.named("暂存架").resolve(in: deck) == .page(first))
  #expect(deck.pages.map(\.id) == ids && deck.selected == selected)
}
