import AppKit
import Testing

@testable import Qiqiao

struct ClipRelinkTests {
  private typealias Tag = NSPasteboard.PasteboardType
  private let old = URL(fileURLWithPath: "/synthetic/原件 样本.txt", isDirectory: false)
  private let new = URL(fileURLWithPath: "/restored/新文件夹/副本 #1.txt", isDirectory: false)
  private var key: Data { Data(old.absoluteString.utf8) }
  private var updated: Data { Data(new.absoluteString.utf8) }

  private func clip(_ parts: [Clip.Part], title: String = "用户标题") -> Clip {
    Clip(
      parts: parts, title: title, source: "合成来源",
      size: parts.flatMap(\.values).reduce(0) { $0 + $1.count })
  }

  @Test func relinksOnlyImportedPartsAndRetainsIdentity() throws {
    let board = ClipBoard(name: "附件", tint: .purple)
    let original = [
      Tag.fileURL.rawValue: key, Tag.URL.rawValue: key,
      Tag.string.rawValue: Data(old.path.utf8),
    ]
    let other = [Tag.fileURL.rawValue: Data("file:///synthetic/unmapped.txt".utf8)]
    let plain = [Tag.string.rawValue: key]
    let existing = clip([original], title: old.path)
    var item = clip(
      [original, plain, other, [Tag.fileURL.rawValue: key, Tag.string.rawValue: key]],
      title: "4 项 · " + old.path)
    item.pinned = true
    item.boardID = board.id
    let history = History(entries: [existing, item], boards: [board])
    let result = try history.relinkingImportedFiles([key: new], after: 1)
    #expect(result.boards == [board] && result.entries.map(\.id) == [existing.id, item.id])
    #expect(result.entries[0].parts == existing.parts && result.entries[0].title == old.path)
    let linked = result.entries[1]
    #expect(linked.created == item.created && linked.source == item.source)
    #expect(linked.pinned && linked.boardID == board.id)
    #expect(linked.title == Clip.titlePrefix(count: 4) + new.path)
    #expect(
      linked.parts[0] == [
        Tag.fileURL.rawValue: updated, Tag.URL.rawValue: updated,
        Tag.string.rawValue: Data(new.path.utf8),
      ])
    #expect(linked.parts[1] == plain && linked.parts[2] == other)
    #expect(linked.parts[3] == [Tag.fileURL.rawValue: updated, Tag.string.rawValue: updated])
    #expect(linked.size == linked.parts.flatMap(\.values).reduce(0) { $0 + $1.count })
    #expect(history.entries[1].parts == item.parts)
  }

  @Test func updatesEveryMatchingRecordWithoutRewritingNotes() throws {
    let note = "原文包含 " + old.path
    let first = clip(
      [[Tag.fileURL.rawValue: key, Tag.string.rawValue: Data(note.utf8)]],
      title: note)
    let second = clip([[Tag.fileURL.rawValue: key]], title: old.absoluteString)
    let history = History(entries: [first, second])
    let result = try history.relinkingImportedFiles([key: new], after: 0)
    #expect(result.entries[0].title == note && result.entries[0].plainText == note)
    #expect(result.entries[0].parts[0][Tag.fileURL.rawValue] == updated)
    #expect(result.entries[1].title == new.absoluteString)
    #expect(result.entries[1].parts == [[Tag.fileURL.rawValue: updated]])
  }

  @Test func matchesTruncatedAutomaticTitle() throws {
    let prefix = "file:///synthetic/" + String(repeating: "a", count: 200)
    let bytes = Data(prefix.utf8)
    let item = clip([[Tag.fileURL.rawValue: bytes]], title: String(prefix.prefix(180)))
    let result = try History(entries: [item]).relinkingImportedFiles([bytes: new], after: 0)
    #expect(result.entries[0].title == new.absoluteString)
  }

  @Test func rejectsUnmatchedKeysInvalidRangesAndNonlocalDestinations() throws {
    let item = clip([[Tag.fileURL.rawValue: key]])
    let history = History(entries: [item])
    for count in [-1, 1, 2] {
      #expect(throws: (any Error).self) {
        try history.relinkingImportedFiles([key: new], after: count)
      }
    }
    let extra = Data("file:///synthetic/missing.txt".utf8)
    #expect(throws: (any Error).self) {
      try history.relinkingImportedFiles([key: new, extra: new], after: 0)
    }
    for text in ["https://example.invalid/t", "file://server/t", "file:///restored/t?query"] {
      let invalid = try #require(URL(string: text))
      #expect(throws: (any Error).self) {
        try history.relinkingImportedFiles([key: invalid], after: 0)
      }
    }
    let invalid = clip([[Tag.fileURL.rawValue: key, Tag.URL.rawValue: extra]])
    #expect(throws: (any Error).self) {
      try History(entries: [invalid]).relinkingImportedFiles([key: new], after: 0)
    }
  }

  @Test func refusesOverBudgetPathGrowth() {
    let filler = Data(repeating: 97, count: 16 * 1024 * 1024 - key.count)
    let item = clip([[Tag.fileURL.rawValue: key], [Tag.html.rawValue: filler]])
    let longer = URL(
      fileURLWithPath: "/synthetic/" + String(repeating: "x", count: 200), isDirectory: false)
    #expect(throws: (any Error).self) {
      try History(entries: [item]).relinkingImportedFiles([key: longer], after: 0)
    }
  }
}
