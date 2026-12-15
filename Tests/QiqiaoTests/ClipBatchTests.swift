import AppKit
import Testing

@testable import Qiqiao

private typealias BatchTag = NSPasteboard.PasteboardType
private func batchClip(_ text: String, parts: [Clip.Part]? = nil) -> Clip {
  Clip(
    parts: parts ?? [[BatchTag.string.rawValue: Data(text.utf8)]],
    title: text, source: "synthetic", size: text.utf8.count)
}

@Test func batchResolvesInDisplayOrderAndPreservesRepresentations() throws {
  let a = batchClip("末项")
  let rich = batchClip(
    "富文本",
    parts: [
      [
        BatchTag.string.rawValue: Data("第一项".utf8), BatchTag.html.rawValue: Data("<p>第一项</p>".utf8),
      ],
      [BatchTag.URL.rawValue: Data("https://example.invalid/".utf8)],
    ])
  let skipped = batchClip("未选")
  let history = History(entries: [a, skipped, rich])
  let visible = ClipRows(entries: history.entries, offsets: [2, 1, 0])
  var batch = ClipBatch()
  batch.toggle(a)
  batch.toggle(rich)
  let selected = try batch.resolve(in: history, visible: visible)
  let original = try selected.combined(plain: false)
  #expect(original.title == "合并复制 · 2 条")
  #expect(original.parts == rich.parts + a.parts)
  #expect(original.size == original.parts.flatMap(\.values).reduce(0) { $0 + $1.count })
  let text = try selected.combined(plain: true)
  #expect(text.parts.count == 1 && text.plainText == "第一项\nhttps://example.invalid/\n末项")
  #expect(text.size == text.plainText?.utf8.count)
  var queue = PasteQueue()
  queue.enqueue(a.id)
  queue.prepare(a.id, change: 23)
  selected.enqueue(into: &queue)
  #expect(queue.ids == [a.id, rich.id, a.id] && queue.prepared == a.id)
  #expect(batch.count == 2 && selected.count == 2)
  batch.selectAll(visible)
  #expect(batch.count == 3)
  batch.toggle(skipped)
  #expect(!batch.contains(skipped))
}

@Test func batchRejectsMissingHiddenOrChangedEntriesAtomically() throws {
  let a = batchClip("甲")
  let b = batchClip("乙")
  var history = History(entries: [a, b])
  var batch = ClipBatch()
  #expect(throws: ClipBatch.Failure.empty) { try batch.resolve(in: history, visible: [a]) }
  batch.selectAll([a, b])
  #expect(throws: ClipBatch.Failure.stale) { try batch.resolve(in: history, visible: [a]) }
  #expect(throws: ClipBatch.Failure.stale) { try batch.resolve(in: history, visible: [a, b, a]) }
  #expect(throws: ClipBatch.Failure.stale) {
    try batch.resolve(in: history, visible: [a, b], now: b.ordinaryDeadline)
  }
  let selected = try batch.resolve(in: history, visible: [a, b])
  history.entries[1].pinned = true
  #expect(throws: ClipBatch.Failure.stale) { try selected.apply(.deleteUnpinned, to: &history) }
  #expect(history.entries.count == 2 && !history.entries[0].pinned)
  history.entries.removeLast()
  #expect(throws: ClipBatch.Failure.stale) { try selected.apply(.pin(true), to: &history) }
  #expect(!history.entries[0].pinned)
}

@Test func batchFavoritesAndDeletionPreserveOutsideScope() throws {
  let board = ClipBoard(name: "示例", tint: .mint)
  var a = batchClip("甲")
  a.pinned = true
  a.boardID = board.id
  let b = batchClip("乙")
  let c = batchClip("未选")
  var history = History(entries: [a, b, c], boards: [board])
  var batch = ClipBatch()
  batch.selectAll([a, b])
  #expect(batch.removable == 1)
  let selected = try batch.resolve(in: history, visible: history.entries)
  #expect(throws: ClipBatch.Failure.boardMissing) {
    try selected.apply(.move(UUID()), to: &history)
  }
  #expect(!history.entries[1].pinned)
  var deletion = history
  let removed = try selected.apply(.deleteUnpinned, to: &deletion)
  #expect(removed == 1 && deletion.entries.map(\.id) == [a.id, c.id])
  let pinned = try selected.apply(.pin(true), to: &history)
  #expect(pinned == 1 && history.entries[0].boardID == board.id)
  batch.selectAll(history.entries.prefix(2))
  let favorites = try batch.resolve(in: history, visible: history.entries)
  #expect(throws: ClipBatch.Failure.expiredFavorite) {
    try favorites.apply(.pin(false), to: &history, now: b.ordinaryDeadline)
  }
  #expect(history.entries[0].pinned && history.entries[1].pinned)
  let moved = try favorites.apply(.move(board.id), to: &history)
  #expect(moved == 1 && history.entries[1].boardID == board.id)
  batch.selectAll(history.entries.prefix(2))
  let filed = try batch.resolve(in: history, visible: history.entries)
  let unpinned = try filed.apply(.pin(false), to: &history)
  #expect(unpinned == 2 && history.entries.allSatisfy { !$0.pinned && $0.boardID == nil })
}

@Test func batchCopyValidatesActualItemAndByteCounts() throws {
  func selection(_ items: [Clip]) throws -> ClipBatch.Selection {
    var batch = ClipBatch()
    batch.selectAll(items)
    return try batch.resolve(in: History(entries: items), visible: items)
  }
  let single = batchClip("x")
  let many = batchClip("many", parts: Array(repeating: single.parts[0], count: 64))
  let group = try selection([single, many])
  #expect(throws: ClipBatch.Failure.tooManyParts) { try group.combined(plain: false) }
  let flattened = try group.combined(plain: true)
  #expect(flattened.size == 129)
  let opaque = batchClip(
    "x", parts: [[BatchTag.png.rawValue: Data([1]), BatchTag.string.rawValue: Data("x".utf8)]])
  let mixed = try selection([single, opaque])
  #expect(throws: ClipBatch.Failure.nonText) { try mixed.combined(plain: true) }
  let file = batchClip(
    "label",
    parts: [
      [
        BatchTag.URL.rawValue: Data("FILE:///tmp/test".utf8),
        BatchTag.string.rawValue: Data("label".utf8),
      ]
    ])
  let fileURL = try selection([file])
  #expect(throws: ClipBatch.Failure.nonText) { try fileURL.combined(plain: true) }
  let limit = 16 * 1024 * 1024
  let large = batchClip(
    "x", parts: [[BatchTag.string.rawValue: Data(repeating: 65, count: limit - 1)]])
  let exact = try selection([single, large])
  let combined = try exact.combined(plain: false)
  #expect(combined.size == limit)
  #expect(throws: ClipBatch.Failure.tooLarge) { try exact.combined(plain: true) }
  let excess = try selection([single, large, batchClip("y")])
  #expect(throws: ClipBatch.Failure.tooLarge) { try excess.combined(plain: false) }
}
