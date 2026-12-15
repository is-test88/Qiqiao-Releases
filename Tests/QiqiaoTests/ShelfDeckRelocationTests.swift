import Foundation
import Testing

@testable import Qiqiao

private func reference(_ name: String) -> URL {
  URL(fileURLWithPath: "/synthetic/" + name, isDirectory: false)
}

@Test func relocationRequiresAnAvailableSourceAndFreeDestination() throws {
  let old = reference("old"), next = reference("next")
  var deck = ShelfDeck()
  let first = deck.selected
  #expect(!deck.canRelocate(old, to: next))
  deck.shelf = Shelf(urls: [old], missing: [old])
  #expect(!deck.canRelocate(old, to: next))
  deck.shelf.missing.remove(old)
  #expect(deck.canRelocate(old, to: next))
  #expect(!deck.canRelocate(old, to: old))
  try deck.create()
  #expect(!deck.canRelocate(old, to: next))
  deck.shelf = Shelf(urls: [next], missing: [next])
  try deck.select(first)
  #expect(!deck.canRelocate(old, to: next))
}

@Test func relocationRejectsTemporaryPathsAndInvalidReferences() throws {
  let old = reference("old"), next = reference("next")
  let temporary = FileManager.default.temporaryDirectory
  for invalid in [
    temporary.appendingPathComponent("Qiqiao-Promises-v1/id/file", isDirectory: false),
    temporary.appendingPathComponent("Qiqiao-Shelf-v1/id/file", isDirectory: false),
    URL(fileURLWithPath: "/synthetic/folder", isDirectory: true),
    try #require(URL(string: "https://example.invalid/file")),
    try #require(URL(string: "file://remote.invalid/file")),
    try #require(URL(string: "file:///synthetic/../next")),
  ] {
    var deck = ShelfDeck()
    deck.shelf = Shelf(urls: [old, invalid])
    let revision = deck.fileRevision
    #expect(!deck.canRelocate(invalid, to: next))
    #expect(!deck.canRelocate(old, to: invalid))
    deck.relocate(invalid, to: next, access: nil)
    deck.relocate(old, to: invalid, access: nil)
    deck.markRelocationUncertain(invalid)
    #expect(deck.shelf.urls == [old, invalid])
    #expect(deck.shelf.missing.isEmpty && deck.fileRevision == revision)
  }
}

@Test func relocationSurvivesUndoAndReopenWithoutChangingPageMetadata() throws {
  let old = reference("old"), next = reference("next"), other = reference("other")
  var deck = ShelfDeck()
  let first = deck.selected
  deck.shelf = Shelf(urls: [other, old], missing: [other])
  try deck.edit(name: "工作", pinned: true, list: true, color: 4)
  try deck.create()
  let second = deck.selected
  deck.shelf = Shelf(urls: [old, other], missing: [old])
  try deck.create()
  let third = deck.selected
  deck.shelf = Shelf(urls: [other, old])
  try deck.close()
  try deck.select(first)
  try deck.transfer([old], to: second, copy: false)
  let before = deck.fileRevision
  deck.relocate(old, to: next, access: nil)
  #expect(deck.fileRevision != before && deck.canUndo && deck.canReopen)
  #expect(deck.selected == first && deck.shelf.urls == [other])
  #expect(deck.pages[1].shelf.urls == [next, other])
  try deck.undo()
  #expect(deck.shelf.urls == [other, next] && deck.shelf.missing == [other])
  #expect(deck.current.name == "工作" && deck.current.pinned && deck.current.list == true)
  #expect(deck.current.color == 4 && deck.selected == first)
  #expect(deck.pages[1].shelf.urls == [next, other] && deck.pages[1].shelf.missing.isEmpty)
  try deck.reopen()
  #expect(deck.selected == third && deck.shelf.urls == [other, next])
  let revision = deck.fileRevision
  deck.relocate(old, to: next, access: nil)
  #expect(deck.fileRevision == revision)
}

@Test func relocationMergesLateCollisionsInStableOrder() {
  let old = reference("old"), next = reference("next"), other = reference("other")
  for urls in [[old, other, next], [next, other, old]] {
    var deck = ShelfDeck()
    deck.shelf = Shelf(urls: urls, missing: [next, other])
    deck.relocate(old, to: next, access: nil)
    #expect(deck.shelf.urls == [next, other])
    #expect(deck.shelf.missing == [other])
  }
}

@Test func uncertainRelocationKeepsPositionAndBlocksStaleUndoAndReopen() throws {
  let old = reference("old"), other = reference("other")
  var deck = ShelfDeck()
  let first = deck.selected
  deck.shelf = Shelf(urls: [other, old])
  try deck.create()
  let second = deck.selected
  deck.shelf = Shelf(urls: [old])
  try deck.create()
  deck.shelf = Shelf(urls: [old, other])
  try deck.close()
  try deck.select(first)
  try deck.transfer([other], to: second, copy: true)
  let before = deck.fileRevision
  deck.markRelocationUncertain(old)
  #expect(deck.fileRevision != before && deck.pages.allSatisfy { $0.shelf.missing == [old] })
  #expect(!deck.canRelocate(old, to: reference("new")))
  let after = deck.fileRevision
  deck.markRelocationUncertain(old)
  #expect(deck.fileRevision == after)
  try deck.undo()
  #expect(deck.pages.allSatisfy { $0.shelf.missing == [old] })
  #expect(deck.shelf.urls == [other, old])
  try deck.reopen()
  #expect(deck.shelf.urls == [old, other] && deck.shelf.missing == [old])
}

@Test func relocationWithoutDestinationAccessCanMarkNewReferenceMissing() throws {
  let old = reference("before"), next = reference("after")
  var deck = ShelfDeck()
  let first = deck.selected
  deck.shelf = Shelf(urls: [old])
  try deck.create()
  let second = deck.selected
  try deck.select(first)
  try deck.transfer([old], to: second, copy: true)
  deck.relocate(old, to: next, access: nil)
  let before = deck.fileRevision
  deck.markRelocationUncertain(next)
  #expect(deck.fileRevision != before)
  #expect(deck.pages.allSatisfy { $0.shelf.urls == [next] && $0.shelf.missing == [next] })
  try deck.undo()
  #expect(deck.shelf.urls == [next] && deck.shelf.missing == [next])
  #expect(deck.pages[1].shelf.urls.isEmpty && deck.pages[1].shelf.missing.isEmpty)
}
