import AppKit
import Testing

@testable import Qiqiao

private typealias DraftTag = NSPasteboard.PasteboardType
private func draftSource(_ part: Clip.Part) -> Clip {
  Clip(
    parts: [part], title: "示例", source: "synthetic",
    size: part.values.reduce(0) { $0 + $1.count })
}

@Test @MainActor func draftTransformsPreserveFavorite() throws {
  let original = "  一\r\n  ab\tDe  "
  let part = [
    DraftTag.string.rawValue: Data(original.utf8), DraftTag.html.rawValue: Data("<b>ab</b>".utf8),
  ]
  var item = draftSource(part)
  item.pinned = true
  let boardID = UUID()
  item.boardID = boardID
  var draft = try #require(ClipDraft(item))
  draft.apply(.trim)
  #expect(draft.text == "一\r\n  ab\tDe")
  draft.apply(.singleLine)
  draft.apply(.upper)
  #expect(draft.text == "一 AB DE")
  draft.apply(.lower)
  draft.reset()
  #expect(draft.text == original && !draft.changed)
  draft.undo()
  #expect(draft.text == "一 ab de")
  let output = try #require(draft.output)
  #expect(output.id != item.id && !output.pinned && output.boardID == nil)
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  #expect(output.restore(to: board))
  #expect(board.string(forType: .string) == "一 ab de")
  #expect(board.data(forType: .html) == nil)
  #expect(item.pinned && item.boardID == boardID && item.parts == [part])
}

@Test @MainActor func draftLinkRetainsAddressAndRespectsFormat() throws {
  let url = "https://example.invalid/a%2Fb?x=2#p?3"
  let item = draftSource([
    DraftTag.URL.rawValue: Data(url.utf8),
    DraftTag.string.rawValue: Data("显示名称".utf8),
  ])
  var draft = try #require(ClipDraft(item))
  #expect(draft.isLink && draft.text == url)
  draft.apply(.removeQuery)
  #expect(draft.text == "https://example.invalid/a%2Fb#p?3")
  draft.apply(.removeFragment)
  let expected = "https://example.invalid/a%2Fb"
  #expect(draft.text == expected)
  let output = try #require(draft.output)
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  for plain in [false, true] {
    _ = try #require(PasteFormat.automatic.write(output, to: board, alwaysPlain: plain))
    #expect(board.string(forType: .string) == expected)
    #expect(board.string(forType: .URL) == (plain ? nil : expected))
  }
  let version = board.changeCount
  for bad in ["", "file:///tmp/test", "https://", "https://a b", "https://a\nb"] {
    draft.replace(bad)
    #expect(draft.output == nil && draft.issue != nil)
  }
  #expect(board.changeCount == version)
}

@Test func draftRejectsNonTextAndMixedItems() {
  let text = DraftTag.string.rawValue
  for type in [DraftTag.png, .fileURL, .tiff] {
    let item = draftSource([type.rawValue: Data([1]), text: Data("label".utf8)])
    #expect(!ClipDraft.supports(item))
  }
  let part = [text: Data("HTTP://example.invalid/".utf8)]
  #expect(ClipDraft(draftSource(part))?.isLink == true)
  let multi = Clip(parts: [part, part], title: "", source: "", size: 46)
  #expect(!ClipDraft.supports(multi))
  #expect(!ClipDraft.supports(draftSource([text: Data([0xff])])))
}

@Test @MainActor func clipEditorRetainsEditsButNeverFollowsChangedBytes() throws {
  let model = Model()
  let part = [DraftTag.string.rawValue: Data("原文".utf8)]
  let item = draftSource(part)
  model.history.entries = [item]
  model.select(.paste)
  model.clipEditor = ClipEditor(copy: item)
  guard case .text(let editor) = model.clipEditor else { Issue.record("没有文字编辑器"); return }
  #expect(model.clipEditor?.hasChanges == false)
  editor.edits.replace("修改后")
  model.select(.shelf)
  let repeated = model.history.add(draftSource(part))
  #expect(repeated)
  model.select(.paste)
  guard case .text(let returned) = model.clipEditor else { Issue.record("重复复制丢失草稿"); return }
  #expect(returned.edits.text == "修改后")
  #expect(model.clipEditor?.hasChanges == true)
  returned.edits.undo()
  #expect(returned.edits.text == "原文")
  #expect(model.clipEditor?.hasChanges == false)
  returned.edits.replace("再修改")
  model.select(.awake)
  let other = draftSource([DraftTag.string.rawValue: Data("替换".utf8)])
  let changed = model.history.entries[0].replacing(parts: other.parts, title: "替换", size: other.size)
  #expect(changed.id == item.id)
  model.history.entries = [changed]
  #expect(model.clipEditor == nil)
  model.clipEditor = ClipEditor(copy: item)
  #expect(model.clipEditor == nil)
}

@Test @MainActor func clipEditorBoardChangesAndSourceRemoval() throws {
  let model = Model()
  let board = ClipBoard(name: "测试板", tint: .purple)
  model.history.boards = [ClipBoard(name: "另一板", tint: .mint), board]
  let draft = BoardDraft(board: board, position: 1)
  model.clipEditor = .board(draft)
  #expect(model.clipEditor?.hasChanges == false)
  draft.position = 0
  #expect(model.clipEditor?.hasChanges == true)
  draft.name = "新名称"
  draft.tint = .blue
  model.select(.capture)
  model.select(.paste)
  guard case .board(let edited) = model.clipEditor else { Issue.record("收藏板修改丢失"); return }
  #expect(edited.name == "新名称" && edited.tint == .blue && edited.position == 0)
  #expect(model.history.boards[1] == board)
  model.history.removeBoard(board.id)
  #expect(model.clipEditor == nil)
  let item = draftSource([DraftTag.string.rawValue: Data("文字".utf8)])
  model.history.entries = [item]
  model.clipEditor = .board(BoardDraft(item: item))
  #expect(model.clipEditor != nil)
  model.history.entries.removeAll()
  #expect(model.clipEditor == nil)
}

@Test @MainActor func clipEditorColorConversionCountsAsUnsavedWithoutTyping() throws {
  let model = Model()
  let item = draftSource(try #require(Clip.nativeColorPart(Data([10, 20, 30, 255]))))
  model.history.entries = [item]
  model.clipEditor = ClipEditor(copy: item)
  guard case .text(let copy) = model.clipEditor else { Issue.record("没有颜色草稿"); return }
  #expect(!copy.edits.changed && model.clipEditor?.hasChanges == false)
  copy.edits.isColor = false
  #expect(!copy.edits.changed && model.clipEditor?.hasChanges == true)
  model.clipEditor = nil
  model.select(.paste)
  #expect(model.clipEditor == nil)
}
