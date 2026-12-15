import AppKit
import Testing

@testable import Qiqiao

@MainActor private final class DestinationProvider: NSObject, NSPasteboardItemDataProvider {
  private(set) var requests = 0
  var onRead: @MainActor () throws -> Void = {}

  func offer(_ board: NSPasteboard, alongside file: URL? = nil) throws {
    let item = NSPasteboardItem()
    try #require(item.setDataProvider(self, forTypes: [.string]))
    var writers: [NSPasteboardWriting] = [item]
    if let file { writers.append(file as NSURL) }
    try #require(board.writeObjects(writers))
    try #require(requests == 0)
  }

  nonisolated func pasteboard(
    _ pasteboard: NSPasteboard?, item: NSPasteboardItem,
    provideDataForType type: NSPasteboard.PasteboardType
  ) {
    // A same-process read on the main actor reenters the model before capture returns.
    guard Thread.isMainThread else {
      Issue.record("测试未能同步进入主线程")
      return
    }
    MainActor.assumeIsolated {
      requests += 1
      do { try onRead() } catch { Issue.record(error) }
    }
    #expect(item.setString("投放备注", forType: type))
  }
}

@MainActor @Test(arguments: [true, false])
func shelfDestinationRejectsUnavailablePageBeforeReading(full: Bool) throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model()
  let target: ShelfTarget
  if full {
    for _ in 1..<ShelfDeck.maxPages { try model.deck.create() }
    target = .new
  } else {
    try model.deck.create()
    target = .page(model.deck.selected)
    try model.deck.close()
  }
  let ids = model.deck.pages.map(\.id)
  let origin = model.deck.selected
  let provider = DestinationProvider()
  try provider.offer(board)
  let version = board.changeCount
  #expect(!model.acceptShelfBoard(board, to: target, activate: true))
  #expect(provider.requests == 0 && board.changeCount == version)
  #expect(model.contentTask == nil && model.deck.selected == origin)
  #expect(model.deck.pages.map(\.id) == ids && model.deck.pages.allSatisfy { $0.shelf.urls.isEmpty })
}

@MainActor @Test(arguments: [true, false])
func shelfDestinationRejectsReentrantPageChange(close: Bool) async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model()
  let origin = model.deck.selected
  try model.deck.create()
  let target = model.deck.selected
  try model.deck.select(origin)
  let provider = DestinationProvider()
  provider.onRead = {
    try model.deck.select(target)
    // Closing this page returns to the original selection. Checking only
    // the selected ID would miss the loss of the requested destination.
    if close { try model.deck.close() }
  }
  try provider.offer(board)
  let version = board.changeCount
  #expect(!model.acceptShelfBoard(board, to: .page(target), activate: false))
  #expect(provider.requests == 1 && board.changeCount == version)
  #expect(model.contentTask == nil && model.contentPage == nil)
  await model.contentTask?.value
  #expect(model.deck.selected == (close ? origin : target))
  #expect(model.deck.pages.map(\.id) == (close ? [origin] : [origin, target]))
  if close { try model.deck.reopen() }
  #expect(model.deck.pages.allSatisfy { $0.shelf.urls.isEmpty && $0.shelf.accesses.isEmpty })
}

@MainActor @Test func shelfDestinationAcceptsInactivePageWithoutTakingFocus() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let file = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString + ".txt").standardizedFileURL
  let bytes = Data("暂存架测试原件".utf8)
  try bytes.write(to: file, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: file) }
  let model = Model()
  let target = model.deck.selected
  try model.deck.create()
  let origin = model.deck.selected
  model.tab = .paste
  model.query = "进行中的搜索"
  let provider = DestinationProvider()
  try provider.offer(board, alongside: file)
  let version = board.changeCount
  try #require(model.acceptShelfBoard(board, to: .page(target), activate: false))
  #expect(provider.requests == 1 && board.changeCount == version)
  let task = try #require(model.contentTask)
  board.clearContents()
  await task.value
  #expect(model.contentTask == nil && model.contentPage == nil)
  #expect(model.deck.selected == origin && model.shelf.urls.isEmpty)
  #expect(model.tab == .paste && model.query == "进行中的搜索")
  #expect(model.deck.pages.map(\.id) == [target, origin])
  let shelf = try #require(model.deck.pages.first?.shelf)
  try #require(shelf.urls.count == 2)
  #expect(shelf.accesses[shelf.urls[0]]?.content == .text("投放备注"))
  #expect(shelf.urls[1] == file)
  #expect(try Data(contentsOf: file) == bytes)
}

@MainActor @Test(arguments: [false, true])
func shelfDestinationRejectsRestoredSelectionDuringRead(reopen: Bool) async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model()
  let other = model.deck.selected
  try model.deck.create()
  let target = model.deck.selected
  let selection = model.shelfSelectionRevision
  let provider = DestinationProvider()
  provider.onRead = {
    if reopen {
      try model.deck.close()
      try #require(model.deck.selected == other)
      try model.deck.reopen()
    } else {
      try model.deck.select(other)
      try #require(model.deck.selected == other)
      try model.deck.select(target)
    }
    // The page list and selection look identical when the provider returns.
    try #require(model.deck.selected == target)
    try #require(model.deck.pages.map(\.id) == [other, target])
  }
  try provider.offer(board)
  let version = board.changeCount
  #expect(!model.acceptShelfBoard(board, to: .page(target), activate: true))
  #expect(provider.requests == 1 && board.changeCount == version)
  #expect(model.shelfSelectionRevision != selection)
  #expect(model.contentTask == nil && model.contentPage == nil)
  await model.contentTask?.value
  #expect(model.deck.selected == target && model.deck.pages.map(\.id) == [other, target])
  #expect(model.deck.pages.allSatisfy { $0.shelf.urls.isEmpty && $0.shelf.accesses.isEmpty })
}
