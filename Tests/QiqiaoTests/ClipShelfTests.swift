import AppKit
import Testing

@testable import Qiqiao

private typealias ShelfTag = NSPasteboard.PasteboardType
private func shelfRecord(_ parts: [Clip.Part], source: String = "测试") -> Clip {
  Clip(
    parts: parts, title: "合成记录", source: source,
    size: parts.flatMap(\.values).reduce(0) { $0 + $1.count })
}

@Test func clipShelfAcceptsNativeFilesOnly() {
  let path = Data("file:///sample/a.txt".utf8)
  let file = [ShelfTag.fileURL.rawValue: path]
  let text = [ShelfTag.string.rawValue: path]
  let alias = [
    ShelfTag.fileURL.rawValue: path, ShelfTag.URL.rawValue: path,
    ShelfTag.string.rawValue: Data("a.txt".utf8),
  ]
  #expect(ClipShelf(shelfRecord([file, alias])) != nil)
  #expect(ClipShelf(shelfRecord([])) == nil)
  #expect(ClipShelf(shelfRecord([text])) == nil)
  #expect(ClipShelf(shelfRecord([file, text])) == nil)
  #expect(ClipShelf(shelfRecord(Array(repeating: file, count: 65))) == nil)
  for other in [
    [ShelfTag.string.rawValue: Data("其他文本".utf8)],
    [ShelfTag.URL.rawValue: Data("https://example.invalid".utf8)],
    [ShelfTag.png.rawValue: Data([1])],
    ["org.nspasteboard.ConcealedType": Data([1])],
  ] {
    let mixed = file.merging(other) { _, b in b }
    #expect(ClipShelf(shelfRecord([mixed])) == nil)
  }
  for bad in [
    "file://remote/sample", "file://user@localhost/test", "https://example.invalid/",
    "file:///a/../b", "file:///a%00b", "file:relative", "file:////server/shared",
  ] {
    let invalid = [ShelfTag.fileURL.rawValue: Data(bad.utf8)]
    #expect(ClipShelf(shelfRecord([file, invalid])) == nil)
  }
}

@Test func clipShelfRechecksHistoryAndDestinationIdentity() throws {
  let part = [ShelfTag.fileURL.rawValue: Data("file:///synthetic/test.txt".utf8)]
  let item = shelfRecord([part])
  let request = try #require(ClipShelf(item))
  var deck = ShelfDeck()
  let id = deck.selected
  let other = shelfRecord([[ShelfTag.string.rawValue: Data("新内容".utf8)]])
  try request.validate(.page(id), entries: [other, item], deck: deck)
  try request.validate(.new, entries: [item], deck: deck)
  #expect(throws: ClipShelf.Failure.changed) {
    try request.validate(.page(id), entries: [other], deck: deck)
  }
  #expect(throws: ClipShelf.Failure.changed) {
    try request.validate(.new, entries: [item], deck: deck, now: item.ordinaryDeadline)
  }
  var history = History()
  let added = history.add(item)
  let replaced = history.add(shelfRecord([part], source: "另一来源"))
  #expect(added && replaced)
  #expect(history.entries.first?.id == item.id)
  #expect(throws: ClipShelf.Failure.changed) {
    try request.validate(.new, entries: history.entries, deck: deck)
  }
  try deck.close()
  try deck.edit(name: "暂存架", pinned: false, list: nil, color: 0)
  #expect(throws: ClipShelf.Failure.closed) {
    try request.validate(.page(id), entries: [item], deck: deck)
  }
  for _ in 1..<ShelfDeck.maxPages { try deck.create() }
  #expect(throws: ClipShelf.Failure.full) {
    try request.validate(.new, entries: [item], deck: deck)
  }
  try request.validate(.page(deck.selected), entries: [item], deck: deck)
}

@Test func clipShelfChecksWholeSelectionAndPreservesOrder() async throws {
  let manager = FileManager.default
  let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try manager.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? manager.removeItem(at: root) }
  let file = root.appendingPathComponent("合成 #1.txt", isDirectory: false)
  try Data([0]).write(to: file)
  let urls = [file, root, file]
  let item = shelfRecord(urls.map { [ShelfTag.fileURL.rawValue: $0.dataRepresentation] })
  let request = try #require(ClipShelf(item))
  let selection = await request.files.selection()
  #expect(selection == .ready(urls))
  try manager.removeItem(at: file)
  let missing = await request.files.selection()
  #expect(missing != .ready([root]))
  guard case .unavailable(let reason) = missing else { throw ClipShelf.Failure.changed }
  #expect(reason.contains("1、3"))
}
