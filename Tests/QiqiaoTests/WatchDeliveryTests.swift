import Foundation
import Testing

@testable import Qiqiao

private func deliveryFolder() throws -> URL {
  let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  return root
}

private func deliveryItems(_ root: URL) throws -> [WatchItem] {
  let files = try WatchScan.read(root, filter: .all, keyword: "").files
  return files.sorted { $0.key.path < $1.key.path }.map { WatchItem(url: $0.key, stamp: $0.value) }
}

@Test @MainActor func watchDeliveryCommitsOnceWithoutChangingFocusOrDuplicating() async throws {
  let root = try deliveryFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let a = root.appendingPathComponent("a.txt")
  let b = root.appendingPathComponent("b.txt")
  try Data([1]).write(to: a)
  try Data([2]).write(to: b)
  let items = try deliveryItems(root)
  try #require(items.count == 2)
  let delivery = try await WatchDelivery.prepare([items[1], items[0], items[1]])
  let model = Model()
  let destination = model.deck.selected
  try model.deck.create()
  let focus = model.deck.selected
  model.tab = .paste
  model.query = "保留搜索"
  model.note = "保留提示"
  var updates = 0
  model.pruneShelves = { updates += 1 }
  model.reveal = { Issue.record("监控投递不应打开面板") }
  model.hide = { Issue.record("监控投递不应关闭面板") }
  #expect(try delivery.apply(to: model, page: destination) == 2)
  let revision = model.deck.fileRevision
  #expect(try delivery.apply(to: model, page: destination) == 0)
  #expect(model.deck.fileRevision == revision && updates == 1)
  #expect(model.deck.selected == focus && model.shelf.urls.isEmpty)
  #expect(model.tab == .paste && model.query == "保留搜索" && model.note == "保留提示")
  #expect(model.deck.pages.first?.shelf.urls == [b.standardizedFileURL, a.standardizedFileURL])
  #expect(try Data(contentsOf: a) == Data([1]))
  #expect(try Data(contentsOf: b) == Data([2]))
}

@Test @MainActor func watchDeliveryRejectsReplacedFilesAndRetiredPageAtomically() async throws {
  let root = try deliveryFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let a = root.appendingPathComponent("a.txt")
  let b = root.appendingPathComponent("b.txt")
  try Data([1]).write(to: a)
  try Data([2]).write(to: b)
  let items = try deliveryItems(root)
  try #require(items.count == 2)
  let delivery = try await WatchDelivery.prepare(items)
  let model = Model()
  let page = model.deck.selected
  let revision = model.deck.fileRevision
  model.busy = true
  #expect(throws: ShelfIntakeError.busy) { try delivery.apply(to: model, page: page) }
  model.busy = false
  try Data([3]).write(to: b, options: .atomic)
  #expect(throws: ShelfIntakeError.changed) { try delivery.apply(to: model, page: page) }
  #expect(model.deck.fileRevision == revision && model.shelf.urls.isEmpty)
  do {
    _ = try await WatchDelivery.prepare(items)
    Issue.record("拒绝已替换的旧扫描项")
  } catch ShelfIntakeError.changed {}
  let fresh = try await WatchDelivery.prepare(deliveryItems(root))
  try model.deck.close()
  #expect(throws: ShelfDeck.Failure.unavailable) { try fresh.apply(to: model, page: page) }
  #expect(model.shelf.urls.isEmpty)
  try model.deck.reopen()
  try FileManager.default.removeItem(at: b)
  try FileManager.default.createSymbolicLink(at: b, withDestinationURL: a)
  #expect(throws: ShelfIntakeError.changed) { try fresh.apply(to: model, page: page) }
  #expect(model.shelf.urls.isEmpty)
}

@Test @MainActor func watchDeliverySurvivesUndoOfEarlierMoveOnEitherPage() async throws {
  let root = try deliveryFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let incoming = root.appendingPathComponent("new.txt")
  try Data([1]).write(to: incoming)
  let delivery = try await WatchDelivery.prepare(deliveryItems(root))
  let original = root.appendingPathComponent("original.txt").standardizedFileURL
  try Data([2]).write(to: original)
  for toDestination in [false, true] {
    let model = Model()
    let source = model.deck.selected
    model.shelf = Shelf(urls: [original])
    try model.deck.create()
    let destination = model.deck.selected
    try model.deck.select(source)
    try model.deck.transfer([original], to: destination, copy: false)
    let target = toDestination ? destination : source
    #expect(try delivery.apply(to: model, page: target) == 1)
    #expect(model.deck.canUndo)
    try model.deck.undo()
    let added = [incoming.standardizedFileURL]
    #expect(model.deck.selected == source)
    #expect(model.shelf.urls == (toDestination ? [original] : [original] + added))
    #expect(model.deck.pages.last?.shelf.urls == (toDestination ? added : []))
  }
}

@Test @MainActor func watchDeliveryRejectsUnreadableItemsAndDeduplicatesLinks() async throws {
  let root = try deliveryFolder()
  let fm = FileManager.default
  defer { try? fm.removeItem(at: root) }
  let a = root.appendingPathComponent("a.txt")
  let b = root.appendingPathComponent("b.txt")
  try Data([1]).write(to: a)
  try fm.linkItem(at: a, to: b)
  let items = try deliveryItems(root)
  try #require(items.count == 2)
  let delivery = try await WatchDelivery.prepare(items)
  let model = Model()
  let page = model.deck.selected
  try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: a.path)
  // Elevated test runners can still read a file with no permission bits.
  if !fm.isReadableFile(atPath: a.path) {
    #expect(throws: ShelfIntakeError.changed) { try delivery.apply(to: model, page: page) }
    #expect(model.shelf.urls.isEmpty)
  }
  try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: a.path)
  #expect(try delivery.apply(to: model, page: page) == 1)
  #expect(model.shelf.urls == [a.standardizedFileURL])
}
