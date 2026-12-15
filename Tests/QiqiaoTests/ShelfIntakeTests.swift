import AppKit
import Testing

@testable import Qiqiao

@MainActor @Test func filePasteIsExplicitAndNonDestructive() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appendingPathComponent("文件.txt")
  try Data().write(to: file)
  #expect(board.writeObjects([file as NSURL, root as NSURL]))
  let count = board.changeCount
  let model = Model()
  model.pasteFiles(from: board)
  model.pasteFiles(from: board)
  #expect(
    model.shelf.urls.map(\.lastPathComponent) == [file.lastPathComponent, root.lastPathComponent])
  #expect(!model.recording)
  #expect(board.changeCount == count)
  board.clearContents()
  board.setString(file.path, forType: .string)
  #expect(throws: ShelfIntakeError.unavailable) { try ShelfIntake.files(from: board) }
  board.clearContents()
  let item = NSPasteboardItem()
  item.setString(file.absoluteString, forType: .fileURL)
  item.setString("private", forType: .init("org.nspasteboard.ConcealedType"))
  board.writeObjects([item])
  #expect(throws: ShelfIntakeError.protected) { try ShelfIntake.files(from: board) }
  #expect(
    NSStringFromSelector(#selector(Host.addFilesToShelf(_:userData:error:)))
      == "addFilesToShelf:userData:error:")
}

@Test func shelfFailedReplacementPreservesPosition() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let files = (0..<4).map { root.appendingPathComponent(String($0)) }
  for index in [0, 2, 3] { try Data().write(to: files[index]) }
  var shelf = Shelf()
  let result = shelf.receive(files)
  #expect(result.added == 3)
  #expect(result.unavailable == 1)
  shelf = Shelf(urls: Array(files.prefix(3)), missing: [files[1]])
  #expect(shelf.replace(files[1], with: files[1]) == .unavailable)
  #expect(shelf.replace(files[1], with: files[2]) == .conflict)
  #expect(shelf.urls == Array(files.prefix(3)))
  #expect(shelf.missing == [files[1]])
  #expect(shelf.replace(files[1], with: files[3]) == .updated)
  #expect(shelf.urls == [files[0], files[3], files[2]])
  #expect(shelf.missing.isEmpty)
  shelf.mergeSession(Shelf(urls: files, missing: [files[1], files[2]]))
  #expect(shelf.urls == [files[0], files[3], files[2], files[1]])
  #expect(shelf.missing == [files[1]])
}

@MainActor @Test func shelfFeedbackReflectsAcceptedFiles() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let missing = root.appendingPathComponent("missing")
  let model = Model()
  #expect(!model.add([missing]))
  #expect(model.shelf.urls.isEmpty)
  #expect(model.note.contains("无法读取"))
  #expect(model.add([missing, root]))
  #expect(model.note.contains("已加入 1 项"))
  #expect(model.note.contains("1 项无法读取"))
  #expect(!model.add([root]))
  #expect(model.note == "没有新增文件")
  #expect(model.shelf.urls.count == 1)
}
