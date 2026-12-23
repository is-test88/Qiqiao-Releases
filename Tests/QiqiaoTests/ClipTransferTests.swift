import AppKit
import Testing

@testable import Qiqiao

@MainActor @Test func manualDropKeepsPinnedBoardAndLeavesRecordingOff() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model()
  let folder = ClipBoard(name: "常用", tint: .blue)
  model.history.boards = [folder]
  #expect(board.setString("周报", forType: .string))
  let version = board.changeCount
  #expect(!model.acceptClipDrop(board))
  model.select(.paste)
  #expect(model.acceptClipDrop(board))
  let original = try #require(model.history.entries.first)
  model.history.file(original, in: folder.id)
  model.queue.enqueue(original.id)
  model.queue.prepare(original.id, change: 42)
  #expect(model.acceptClipDrop(board))
  let newer = try #require(model.history.entries.first)
  #expect(model.history.entries.count == 1)
  #expect(newer.id == original.id && newer.pinned && newer.boardID == folder.id)
  #expect(board.changeCount == version)
  #expect(!model.recording && !model.historyStorage.enabled)
  #expect(model.queue.prepared == original.id)
  #expect(model.dragWriters(original).isEmpty)
  #expect(model.dragWriters(newer).count == 1)
  model.history.entries.removeAll()
  #expect(model.dragWriters(newer).isEmpty)
}

@MainActor @Test func manualDropExplainsTheExpandedGridLimitAndAcceptsTheNextItem() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model()
  model.select(.paste)
  let grid = Data(String(repeating: "A\tB\n", count: SheetBlocks.budget / 4 + 1).utf8)
  try #require(board.setData(grid, forType: .string))
  let version = board.changeCount
  let generation = model.historyGeneration
  var hint = ""
  let result = model.acceptClipDrop(board, onFailure: { hint = $0 })
  #expect(!result && hint.contains("分批") && hint.contains("16 MiB"))
  #expect(model.history.entries.isEmpty && model.historyGeneration == generation)
  #expect(!model.recording && board.changeCount == version)
  board.clearContents()
  try #require(board.setString("一小段", forType: .string))
  #expect(model.acceptClipDrop(board))
  #expect(model.history.entries.map(\.title) == ["一小段"] && !model.recording)
}

@MainActor @Test func manualDropRejectsWholeGroupWithoutChangingHistory() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model()
  model.select(.paste)
  let rejected = NSPasteboard.withUniqueName()
  defer { rejected.releaseGlobally() }
  #expect(rejected.setString("示例", forType: .string))
  #expect(rejected.setString("1", forType: .init("org.nspasteboard.ConcealedType")))
  var inline = ""
  let accepted = model.acceptClipDrop(rejected, onFailure: { inline = $0 })
  #expect(!accepted && inline.contains("私密") && model.note.isEmpty && model.history.entries.isEmpty)
  #expect(!model.recording)
  #expect(board.setString("原记录", forType: .string))
  #expect(model.acceptClipDrop(board))
  let generation = model.historyGeneration
  for (type, value) in [
    ("org.nspasteboard.ConcealedType", "1"), ("public.file-url", "file://remote/doc"),
    ("public.png", "invalid"),
  ] {
    let safe = NSPasteboardItem()
    let other = NSPasteboardItem()
    safe.setString("不得只导入这一项", forType: .string)
    other.setData(Data(value.utf8), forType: .init(type))
    board.clearContents()
    #expect(board.writeObjects([safe, other]))
    #expect(!model.acceptClipDrop(board))
  }
  #expect(model.historyGeneration == generation)
  #expect(model.history.entries.map(\.title) == ["原记录"])
}
