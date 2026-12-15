import AppKit
import Testing

@testable import Qiqiao

@MainActor private func fillIntakeBoard(
  _ board: NSPasteboard, _ values: [(NSPasteboard.PasteboardType, String)]
) throws {
  let items = try values.map { type, value in
    let item = NSPasteboardItem()
    try #require(item.setString(value, forType: type))
    return item
  }
  board.clearContents()
  try #require(board.writeObjects(items))
}

@MainActor @Test func shelfContentIntakeKeepsCapturedValuesAndOriginalPage() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model()
  let destination = model.deck.selected
  let address = try #require(URL(string: "https://example.org/page?q=1"))
  try fillIntakeBoard(board, [(.string, "原始文字"), (.URL, address.absoluteString)])
  var feedback = [String]()
  try #require(
    model.acceptShelfBoard(board, to: .page(destination), activate: true) {
      feedback.append($0)
    })
  let intake = try #require(model.contentTask)
  #expect(model.contentPage == destination && model.shelf.urls.isEmpty)

  // Stay on the main actor until the destination, clipboard and focus have diverged.
  try model.deck.create()
  let current = model.deck.selected
  model.tab = .paste
  model.query = "其他任务"
  try fillIntakeBoard(board, [(.string, "后来复制的文字")])
  let version = board.changeCount
  #expect(!model.acceptShelfBoard(board, to: .new, activate: true))
  await intake.value

  #expect(model.contentTask == nil && model.contentPage == nil)
  #expect(model.deck.selected == current && model.shelf.urls.isEmpty && model.deck.pages.count == 2)
  #expect(model.tab == .paste && model.query == "其他任务")
  let shelf = try #require(model.deck.pages.first(where: { $0.id == destination })?.shelf)
  let received = shelf.urls.compactMap { shelf.accesses[$0]?.content }
  #expect(shelf.urls.count == 2 && received == [.text("原始文字"), .link(address)])
  #expect(feedback.count == 1 && board.changeCount == version)
}

@MainActor @Test func shelfContentIntakeCancellationDoesNotCreateAPageOrBlockRetry() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model()
  let original = model.deck.selected
  try fillIntakeBoard(board, [(.string, "取消时不应加入")])
  var callbacks = 0
  try #require(model.acceptShelfBoard(board, to: .new, activate: true) { _ in callbacks += 1 })
  let intake = try #require(model.contentTask)
  intake.cancel()
  await intake.value
  #expect(model.contentTask == nil && model.contentPage == nil && callbacks == 0)
  #expect(
    model.deck.pages.count == 1 && model.deck.selected == original && model.shelf.urls.isEmpty)

  try fillIntakeBoard(board, [(.string, "重试")])
  try #require(model.acceptShelfBoard(board, to: .new, activate: false))
  await model.contentTask?.value
  #expect(
    model.deck.pages.count == 2 && model.deck.selected == original && model.shelf.urls.isEmpty)
  let added = try #require(model.deck.pages.last?.shelf)
  let url = try #require(added.urls.first)
  #expect(added.urls.count == 1 && added.accesses[url]?.content == .text("重试"))
}

@MainActor @Test func shelfContentIntakeClosingAndReopeningTargetCannotRevivePendingWork()
  async throws
{
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model()
  try model.deck.create()
  let destination = model.deck.selected
  try fillIntakeBoard(board, [(.string, "已关闭的目标架")])
  try #require(model.acceptShelfBoard(board, to: .page(destination), activate: false))
  let intake = try #require(model.contentTask)
  try model.deck.close()
  #expect(intake.isCancelled)
  try model.deck.reopen()
  #expect(model.deck.selected == destination)
  await intake.value
  #expect(model.contentTask == nil && model.contentPage == nil)
  #expect(model.deck.pages.allSatisfy { $0.shelf.urls.isEmpty && $0.shelf.accesses.isEmpty })
  try model.deck.close()
  #expect(!model.acceptShelfBoard(board, to: .page(destination), activate: false))
  #expect(model.contentTask == nil && model.deck.pages.count == 1)
}

@MainActor @Test func shelfContentIntakeRejectsWholeBatchOnDecodeOrMaterializationFailure()
  async throws
{
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model()
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let existing = root.appendingPathComponent("原件.txt").standardizedFileURL
  let disappearing = root.appendingPathComponent("临时文件.txt")
  try Data([42]).write(to: existing)
  try Data([1]).write(to: disappearing)
  try #require(model.add([existing]))
  let original = model.deck.selected
  let before = model.deck.snapshot
  let failures: [(ShelfTarget, NSPasteboard.PasteboardType, String)] = [
    (.page(original), .URL, "https://name:password@example.org/project"),
    (.new, .fileURL, disappearing.absoluteString),
  ]
  for (target, type, value) in failures {
    try fillIntakeBoard(board, [(.string, "不能单独加入"), (type, value)])
    var feedback = [String]()
    try #require(model.acceptShelfBoard(board, to: target, activate: true) { feedback.append($0) })
    let intake = try #require(model.contentTask)
    if type == .fileURL {
      // Capture succeeded. The later file disappears after the first text was accepted for staging.
      try FileManager.default.removeItem(at: disappearing)
    }
    await intake.value
    #expect(feedback.count == 1 && model.contentTask == nil && model.contentPage == nil)
    #expect(model.deck.selected == original && model.deck.pages.count == 1)
    #expect(model.deck.fileRevision == before.fileRevision && model.shelf.urls == [existing])
    #expect(model.shelf.accesses.values.allSatisfy { $0.content == nil })
  }
  #expect(try Data(contentsOf: existing) == Data([42]))
}

@Test func shelfStorageFiltersContentAcrossPagesWithoutChangingLiveShelves() throws {
  var deck = ShelfDeck()
  let first = deck.selected
  let note = try ShelfAccess.materialize(.text("合成文字"))
  let linkURL = try #require(URL(string: "https://example.org/"))
  let link = try ShelfAccess.materialize(.link(linkURL))
  let original = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  deck.shelf = Shelf(
    urls: [note.url, original], missing: [original], accesses: [note.url: note.access])
  let defaultSnapshot = deck.snapshotForStorage(includingContent: false)
  #expect(defaultSnapshot.layout == nil && defaultSnapshot.files == [original])
  #expect(defaultSnapshot.missing == [original] && defaultSnapshot.accesses.isEmpty)
  #expect(deck.snapshotForStorage(includingContent: true).files == [note.url, original])

  try deck.create()
  let second = deck.selected
  deck.shelf = Shelf(urls: [link.url], missing: [link.url], accesses: [link.url: link.access])
  try deck.select(first)
  try deck.transfer([note.url], to: second, copy: true)
  try deck.select(second)
  try deck.edit(name: "合成架", pinned: true, list: true, color: 3)
  let revision = deck.fileRevision
  let filtered = deck.snapshotForStorage(includingContent: false)
  let layout = try #require(filtered.layout)
  #expect(layout.selected == second && layout.items.map(\.id) == [first, second])
  #expect(layout.items.map(\.urls) == [[original], []])
  #expect(layout.items[1].pinned && layout.items[1].name == "合成架")
  #expect(
    filtered.files == [original] && filtered.missing == [original] && filtered.accesses.isEmpty)
  #expect(ShelfLayout.valid(layout, files: filtered.files))

  let complete = deck.snapshotForStorage(includingContent: true)
  #expect(
    complete.files == [note.url, original, link.url] && complete.missing == [original, link.url])
  #expect(complete.accesses[note.url]?.content == .text("合成文字"))
  #expect(complete.accesses[link.url]?.content == .link(linkURL))
  let rebuilt = try ShelfDeck(restoring: complete)
  #expect(rebuilt.pages.map { $0.shelf.urls } == [[note.url, original], [link.url, note.url]])
  #expect(
    deck.fileRevision == revision && filtered.fileRevision == revision
      && complete.fileRevision == revision)
  #expect(deck.shelf.urls == [link.url, note.url] && deck.selected == second)
}

@MainActor @Test func shelfFloatingIntakePresentsOnlyNewPageWithoutNavigating() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model()
  let origin = model.deck.selected
  model.settings = true
  var presented: [UUID] = []
  model.floatShelf = { presented.append($0) }
  try fillIntakeBoard(board, [(.string, "副本")])
  let accepted = model.acceptShelfBoard(board, to: .new, activate: false, floatOnSuccess: true)
  try #require(accepted)
  let task = try #require(model.contentTask)
  await task.value
  let page = try #require(model.deck.pages.first { $0.id != origin })
  #expect(model.settings && model.deck.selected == origin && presented == [page.id] && page.shelf.urls.count == 1)
}
