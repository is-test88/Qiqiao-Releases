import Foundation
import Testing

@testable import Qiqiao

struct ShelfTrashDeckTests {
  private func file(_ name: String) -> URL {
    URL(fileURLWithPath: "/synthetic/" + name, isDirectory: false)
  }

  @Test func batchRestoresInReverseAcrossLiveClosedAndTransferCopies() throws {
    let a = file("a")
    let b = file("b")
    let c = file("c")
    let d = file("d")
    var deck = ShelfDeck()
    let first = deck.selected
    deck.shelf = Shelf(urls: [a, b, c, d], missing: [d])
    try deck.create()
    let second = deck.selected
    deck.shelf = Shelf(urls: [c, a], missing: [c])
    try deck.create()
    let third = deck.selected
    deck.shelf = Shelf(urls: [c, b, a])
    try deck.close()
    try deck.select(first)
    try deck.transfer([b, c], to: second, copy: false)
    let before = deck.fileRevision
    let placements = [b, c].map { deck.detachTrashed($0) }
    #expect(deck.fileRevision != before && deck.canUndo && deck.canReopen)
    #expect(deck.pages.map { $0.shelf.urls } == [[a, d], [a]])
    #expect(deck.snapshot.files == [a, d] && deck.snapshot.missing == [d])
    try deck.edit(name: "已更名", pinned: true, list: true, color: 4)
    let removed = deck.fileRevision
    for entry in placements.reversed() {
      let restored = deck.restoreTrashed(entry, access: nil)
      #expect(restored)
    }
    #expect(deck.fileRevision != removed && deck.selected == first)
    #expect(deck.pages.map { $0.shelf.urls } == [[a, d], [c, a, b]])
    try deck.undo()
    #expect(deck.pages.map { $0.shelf.urls } == [[a, b, c, d], [c, a]])
    #expect(deck.shelf.missing == [d] && deck.pages[1].shelf.missing == [c])
    #expect(deck.current.name == "已更名" && deck.current.pinned && deck.current.color == 4)
    try deck.reopen()
    #expect(deck.selected == third && deck.shelf.urls == [c, b, a])
  }

  @Test func crossShelfUndoBeforeTrashUndoRestoresOnlyOriginalMembership() throws {
    let a = file("a")
    let b = file("b")
    let c = file("c")
    for copy in [true, false] {
      var deck = ShelfDeck()
      let first = deck.selected
      deck.shelf = Shelf(urls: [a, b])
      try deck.create()
      let second = deck.selected
      try deck.select(first)
      try deck.transfer([a], to: second, copy: copy)
      let receipt = deck.detachTrashed(a)
      try deck.undo()
      #expect(deck.pages.map { $0.shelf.urls } == [[b], []])
      try deck.appendWatched(Shelf(urls: [c]), to: first)
      let restored = deck.restoreTrashed(receipt, access: nil)
      #expect(restored && !deck.canUndo)
      #expect(deck.pages.map { $0.shelf.urls } == [[a, b, c], []])
    }
  }

  @Test func newTransferAndReopenedPageKeepLaterEdits() throws {
    let a = file("a")
    let b = file("b")
    let c = file("c")
    let d = file("d")
    var deck = ShelfDeck()
    let first = deck.selected
    deck.shelf = Shelf(urls: [a, b, c])
    try deck.create()
    let second = deck.selected
    deck.shelf = Shelf(urls: [b])
    try deck.close()
    let receipt = deck.detachTrashed(b)
    try deck.reopen()
    try deck.select(first)
    deck.shelf = Shelf(urls: [d, c])
    try deck.transfer([d], to: second, copy: false)
    let restored = deck.restoreTrashed(receipt, access: nil)
    #expect(restored && deck.canUndo)
    #expect(deck.pages.map { $0.shelf.urls } == [[b, c], [b, d]])
    try deck.undo()
    #expect(deck.pages.map { $0.shelf.urls } == [[d, b, c], [b]])
  }

  @Test func conflictPreservesReplacementAndRestoresOtherPages() throws {
    let a = file("a")
    let b = file("b")
    var deck = ShelfDeck()
    deck.shelf = Shelf(urls: [a, b])
    try deck.create()
    deck.shelf = Shelf(urls: [a, b])
    let receipt = deck.detachTrashed(a)
    deck.shelf = Shelf(urls: [b, a], missing: [a])
    let restored = deck.restoreTrashed(receipt, access: nil)
    #expect(!restored && deck.shelf.missing == [a])
    #expect(deck.pages.map { $0.shelf.urls } == [[a, b], [b, a]])
    let revision = deck.fileRevision
    let repeated = deck.restoreTrashed(receipt, access: nil)
    #expect(!repeated && revision == deck.fileRevision)
  }

  @Test func evictedClosedPageIsNeverRecreated() throws {
    let a = file("a")
    var deck = ShelfDeck()
    deck.shelf = Shelf(urls: [a])
    try deck.close()
    let receipt = deck.detachTrashed(a)
    for _ in 0..<5 { try deck.close() }
    let revision = deck.fileRevision
    let restored = deck.restoreTrashed(receipt, access: nil)
    #expect(!restored && deck.fileRevision == revision && deck.shelf.urls.isEmpty)
    for _ in 0..<5 { try deck.reopen() }
    #expect(deck.pages.allSatisfy { $0.shelf.urls.isEmpty })
  }

  @Test func rejectsTemporaryAndUnknownReferences() {
    let temp = FileManager.default.temporaryDirectory
    let urls = [
      temp.appendingPathComponent("Qiqiao-Promises-v1/id/file", isDirectory: false),
      temp.appendingPathComponent("Qiqiao-Shelf-v1/id/file", isDirectory: false),
      URL(fileURLWithPath: "/synthetic/folder", isDirectory: true),
    ]
    var deck = ShelfDeck()
    deck.shelf = Shelf(urls: urls)
    let revision = deck.fileRevision
    for url in urls + [file("absent")] {
      let receipt = deck.detachTrashed(url)
      let restored = deck.restoreTrashed(receipt, access: nil)
      #expect(!restored)
    }
    #expect(deck.shelf.urls == urls && deck.fileRevision == revision)
  }
}
