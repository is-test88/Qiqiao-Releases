import Foundation
import Testing

@testable import Qiqiao

private func deckReferences(_ count: Int) -> [URL] {
  let root = URL(fileURLWithPath: "/synthetic/" + UUID().uuidString, isDirectory: true)
  return (0..<count).map { root.appendingPathComponent(String($0), isDirectory: false) }
}

@Test func deckValidatesPageIdentitiesAndDisplayPreferences() throws {
  var deck = ShelfDeck()
  let first = deck.selected
  #expect(deck.current.name == "暂存架")
  #expect(deck.current.list == nil && !deck.current.pinned)
  try deck.create()
  #expect(deck.current.name == "暂存架 2")
  try deck.edit(name: "  Work  ", pinned: true, list: true, color: 5)
  let second = deck.current
  #expect(second.name == "Work" && second.color == 5 && second.list == true)
  #expect(throws: ShelfDeck.Failure.pinned) { try deck.close() }
  #expect(!deck.canReopen)
  try deck.select(first)
  #expect(throws: ShelfDeck.Failure.duplicate) {
    try deck.edit(name: "work ", pinned: true, list: false, color: 1)
  }
  for invalid in [
    "  ", "a\nb", "a\u{2028}b", "a" + String(repeating: "\u{0301}", count: 130), "中\u{0}文",
    String(repeating: "字", count: 33),
  ] {
    #expect(throws: ShelfDeck.Failure.name) {
      try deck.edit(name: invalid, pinned: true, list: false, color: 1)
    }
  }
  for color in [-1, 6] {
    #expect(throws: ShelfDeck.Failure.color) {
      try deck.edit(name: "合法", pinned: true, list: false, color: color)
    }
  }
  #expect(deck.current.name == "暂存架" && deck.current.list == nil)
  let page = ShelfDeck.Page(
    id: first, name: "  WORK ", pinned: false, list: false, color: 0, shelf: Shelf())
  #expect(throws: ShelfDeck.Failure.duplicate) {
    try ShelfDeck(pages: [second, page], selected: first)
  }
  #expect(throws: ShelfDeck.Failure.invalid) {
    try ShelfDeck(pages: [page, page], selected: first)
  }
  #expect(throws: ShelfDeck.Failure.invalid) { try ShelfDeck(pages: [page], selected: UUID()) }
  #expect(throws: ShelfDeck.Failure.invalid) { try ShelfDeck(pages: [], selected: first) }
  let refs = deckReferences(2)
  for shelf in [Shelf(urls: [refs[0], refs[0]]), Shelf(urls: [refs[0]], missing: [refs[1]])] {
    let bad = ShelfDeck.Page(name: "错误", shelf: shelf)
    #expect(throws: ShelfDeck.Failure.invalid) { try ShelfDeck(pages: [bad], selected: bad.id) }
  }
  let restored = try ShelfDeck(pages: deck.pages, selected: second.id)
  #expect(restored.current.pinned && restored.current.name == "Work")
  #expect(!restored.canUndo && !restored.canReopen)
}

@Test func deckTransferPreservesOrderMissingReferencesAndSubsequentMetadata() throws {
  let files = deckReferences(6)
  let source = Shelf(
    urls: [files[3], files[0], files[2], files[1], files[4]], missing: [files[1], files[4]])
  let target = Shelf(urls: [files[5], files[1], files[2]], missing: [files[2]])
  var deck = ShelfDeck()
  let first = deck.selected
  deck.shelf = source
  try deck.create()
  let second = deck.selected
  deck.shelf = target
  try deck.select(first)
  let group: Set<URL> = [files[1], files[2], files[3], files[4]]
  try deck.transfer(group, to: second, copy: false)
  #expect(deck.selected == first)
  #expect(deck.shelf.urls == [files[0]] && deck.shelf.missing.isEmpty)
  try deck.select(second)
  #expect(deck.shelf.urls == [files[5], files[1], files[2], files[3], files[4]])
  #expect(deck.shelf.missing == [files[4]])
  try deck.edit(name: "已重命名", pinned: true, list: false, color: 3)
  try deck.undo()
  #expect(deck.selected == second && deck.current.pinned && deck.current.name == "已重命名")
  #expect(deck.shelf.urls == target.urls && deck.shelf.missing == target.missing)
  try deck.select(first)
  #expect(deck.shelf.urls == source.urls && deck.shelf.missing == source.missing)
  #expect(!deck.canUndo)
  #expect(throws: ShelfDeck.Failure.undo) { try deck.undo() }
}

@Test func deckCopyAndInvalidTransfersDoNotOverwriteLaterChanges() throws {
  let refs = deckReferences(4)
  var deck = ShelfDeck()
  let first = deck.selected
  try deck.create()
  let second = deck.selected
  deck.shelf = Shelf(urls: [refs[0], refs[1]], missing: [refs[1]])
  try deck.transfer([refs[0], refs[1]], to: first, copy: true)
  #expect(deck.shelf.urls == [refs[0], refs[1]])
  #expect(deck.canUndo)
  #expect(throws: ShelfDeck.Failure.selection) { try deck.transfer([], to: first, copy: false) }
  #expect(throws: ShelfDeck.Failure.selection) {
    try deck.transfer([refs[1], refs[2]], to: first, copy: false)
  }
  #expect(throws: ShelfDeck.Failure.same) { try deck.transfer([refs[0]], to: second, copy: true) }
  #expect(throws: ShelfDeck.Failure.unavailable) {
    try deck.transfer([refs[0]], to: UUID(), copy: true)
  }
  try deck.transfer([refs[0]], to: first, copy: true)
  try deck.undo()
  try deck.select(first)
  #expect(deck.shelf.urls.isEmpty)
  try deck.select(second)
  try deck.transfer([refs[1]], to: first, copy: true)
  try deck.select(first)
  #expect(deck.shelf.missing == [refs[1]])
  deck.shelf.urls.append(refs[3])
  #expect(!deck.canUndo)
  #expect(throws: ShelfDeck.Failure.undo) { try deck.undo() }
  #expect(deck.shelf.urls == [refs[1], refs[3]])
  try deck.transfer([refs[3]], to: second, copy: false)
  try deck.close()
  #expect(!deck.canUndo)
  #expect(deck.shelf.urls == [refs[0], refs[1], refs[3]])
}

@Test func deckArchivesFiveAndReopensWithoutNameCollisions() throws {
  var deck = ShelfDeck()
  let refs = deckReferences(6)
  var ids: [UUID] = []
  let name = String(repeating: "字", count: 32)
  for i in refs.indices {
    try deck.edit(name: name, pinned: false, list: false, color: i)
    deck.shelf = Shelf(urls: [refs[i]], missing: [refs[i]])
    ids.append(deck.selected)
    try deck.close()
    #expect(deck.pages.count == 1 && deck.shelf.urls.isEmpty)
    #expect(deck.canReopen)
  }
  for i in (1...5).reversed() {
    try deck.reopen()
    #expect(deck.selected == ids[i])
    #expect(deck.current.color == i && deck.current.list == false)
    #expect(deck.shelf.urls == [refs[i]] && deck.shelf.missing == [refs[i]])
  }
  #expect(deck.pages.allSatisfy { $0.name.count <= 32 })
  #expect(Set(deck.pages.map(\.name)).count == 6)
  #expect(!deck.canReopen)
  #expect(throws: ShelfDeck.Failure.archive) { try deck.reopen() }
}

@Test func deckCapacityRejectsCreationRestorationAndReopening() throws {
  var deck = ShelfDeck()
  let initial = deck.selected
  try deck.close()
  for _ in 1..<32 { try deck.create() }
  #expect(!deck.canReopen)
  #expect(throws: ShelfDeck.Failure.limit) { try deck.create() }
  #expect(throws: ShelfDeck.Failure.limit) { try deck.reopen() }
  try deck.close()
  try deck.close()
  try deck.close()
  try deck.reopen()
  try deck.reopen()
  try deck.reopen()
  #expect(deck.pages.count == 32)
  #expect(!deck.pages.contains { $0.id == initial })
  #expect(throws: ShelfDeck.Failure.limit) {
    try ShelfDeck(pages: deck.pages + [.init(id: initial, name: "多出")], selected: initial)
  }
}
