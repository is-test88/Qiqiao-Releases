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

@MainActor @Test func manualDropRejectsWholeGroupWithoutChangingHistory() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model()
  model.select(.paste)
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
