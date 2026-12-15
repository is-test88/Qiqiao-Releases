import AppKit
import Testing

@testable import Qiqiao

struct ClipReadScopeTests {
  private typealias Tag = NSPasteboard.PasteboardType

  private func item(_ text: String) -> Clip {
    Clip(
      parts: [[Tag.string.rawValue: Data(text.utf8)]], title: "标题哨兵", source: "来源哨兵",
      size: text.utf8.count)
  }

  @Test func queryOnlySearchesExplicitlySelectedBodies() throws {
    let board = ClipBoard(name: "收藏板哨兵", tint: .pink)
    let visible = item("中文 Apple\n第二行\t🍊")
    let other = item("中文 apple 隔离哨兵")
    let last = item("另一个 APPLE")
    var history = History(entries: [visible, other, last], boards: [board])
    #expect(history.file(visible, in: board.id) == true)
    #expect(history.file(other, in: board.id) == true)
    let scope = try ClipReadScope(history: history, ids: [last.id, visible.id])
    #expect(scope.entries.map(\.id) == [visible.id, last.id])
    #expect(scope.search("中文", limit: 1) == ["中文 Apple\n第二行\t🍊"])
    #expect(scope.search("apple", limit: 10) == ["中文 Apple\n第二行\t🍊", "另一个 APPLE"])
    #expect(scope.search("Apple", limit: 1) == ["中文 Apple\n第二行\t🍊"])
    #expect(scope.search("哨兵", limit: 10) == [])
    #expect(scope.search("zhongwen", limit: 10) == [])
    let second = try ClipReadScope(history: history, ids: [other.id])
    #expect(second.search("哨兵", limit: 1) == ["中文 apple 隔离哨兵"])
    #expect(second.search("第二行", limit: 1) == [])
  }

  @Test func exactSelectionIsRequired() throws {
    let entries = (0...50).map { item("合成样本 \($0)") }
    let ids = Set(entries.map(\.id))
    let history = History(entries: entries)
    #expect(throws: ClipReadScope.Failure.count) { try ClipReadScope(history: history, ids: []) }
    #expect(throws: ClipReadScope.Failure.count) { try ClipReadScope(history: history, ids: ids) }
    let fifty = try ClipReadScope(history: history, ids: Set(entries.prefix(50).map(\.id)))
    #expect(fifty.search("合成", limit: 10)?.count == 10)
    let one = entries[0]
    #expect(throws: ClipReadScope.Failure.changed) {
      try ClipReadScope(history: history, ids: [one.id, UUID()])
    }
    #expect(throws: ClipReadScope.Failure.changed) {
      try ClipReadScope(history: History(entries: [one, one]), ids: [one.id])
    }
    let invalid = item("file:///synthetic/ignored")
    let mixed = History(entries: [one, invalid])
    #expect(throws: ClipReadScope.Failure.unsupported) {
      try ClipReadScope(history: mixed, ids: [one.id, invalid.id])
    }
    #expect(try ClipReadScope(history: mixed, ids: [one.id]).entries.count == 1)
  }

  @Test func excludesFileAndRichRepresentationsRegardlessOfVisibleString() {
    let original = item("a")
    let data = Data("a".utf8)
    let text = [Tag.string.rawValue: data]
    let cases: [[Clip.Part]] = [
      [], [text, text], [[Tag.URL.rawValue: data]], [[Tag.fileURL.rawValue: data]],
      [[Tag.string.rawValue: data, Tag.html.rawValue: data]],
      [[Tag.string.rawValue: data, Tag.fileURL.rawValue: data]],
      [[Tag.string.rawValue: data, "org.nspasteboard.ConcealedType": data]],
      [[Tag.string.rawValue: Data([0xff])]],
    ]
    for parts in cases {
      let size = parts.flatMap(\.values).reduce(0) { $0 + $1.count }
      #expect(!ClipReadScope.eligible(original.replacing(parts: parts, title: "a", size: size)))
    }
    #expect(!ClipReadScope.eligible(original.replacing(parts: [text], title: "a", size: 2)))
  }

  @Test func rejectsPathsHiddenCharactersAndOversizedBodies() {
    for text in [
      "", "  \r\n\t", "隐藏\u{0}符", "隐\u{200B}藏", "a\u{202E}b", "a\u{FEFF}",
      "a\u{FFFC}", "a\u{7f}", "a\u{85}", "a\u{2066}b", "a\u{AD}b", "a\u{1B}b",
      "FILE:///synthetic/a", "说明：/Users/example/file", "~/", "~/private.txt", "../secret",
      "位置 /mnt/a", #"C:\tmp\x"#, #"\\server\secret"#, "./local", "folder/item.pdf",
      "file%3A%2F%2F%2Fhidden", "内容\n/tmp/说明", String(repeating: "a", count: 4097),
    ] {
      #expect(!ClipReadScope.eligible(item(text)))
    }
    #expect(ClipReadScope.eligible(item("中文\tA\r\n🍊")))
    #expect(ClipReadScope.eligible(item(String(repeating: "橘", count: 1365) + "1")))
    #expect(!ClipReadScope.eligible(item(String(repeating: "橘", count: 1366))))
  }

  @Test func validatesParametersAndFailsClosedAtDeadline() throws {
    let note = item("说明")
    var pinned = item("收藏")
    pinned.pinned = true
    let history = History(entries: [pinned, note])
    let scope = try ClipReadScope(history: history, ids: [pinned.id, note.id])
    for query in [
      "", " \t\n", "a\u{200D}", String(repeating: "中", count: 129),
      "a" + String(repeating: "\u{301}", count: 512),
    ] {
      #expect(scope.search(query, limit: 1) == nil)
    }
    #expect(scope.search(String(repeating: "中", count: 128), limit: 1) == [])
    for count in [-1, 0, 11, Int.max] {
      #expect(scope.search("说明", limit: count) == nil)
    }
    let deadline = note.ordinaryDeadline
    #expect(scope.search("收藏", limit: 1, now: deadline) == nil)
    #expect(throws: ClipReadScope.Failure.unsupported) {
      try ClipReadScope(history: history, ids: [note.id], now: deadline)
    }
    let kept = try ClipReadScope(history: history, ids: [pinned.id], now: deadline)
    #expect(kept.search("收藏", limit: 1, now: deadline) == ["收藏"])
  }
}
