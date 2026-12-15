import AppKit
import Testing

@testable import Qiqiao

@MainActor private func shelfNote(_ value: String) -> NSPasteboardItem {
  let item = NSPasteboardItem()
  item.setString(value, forType: .string)
  return item
}

@Test @MainActor func shelfBoardKeepsOrderAndCapturesBeforeDecode() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data([7]).write(to: file)
  defer { try? FileManager.default.removeItem(at: file) }
  let address = try #require(URL(string: "https://example.invalid/q?q=1"))
  let link = shelfNote("标题")
  #expect(link.setString(address.absoluteString, forType: .URL))
  let local = shelfNote("显示名称")
  #expect(local.setString(file.absoluteString, forType: .fileURL))
  let picture = shelfNote("图片说明")
  let bitmap = try #require(
    NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 1,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0))
  bitmap.setColor(.red, atX: 0, y: 0)
  bitmap.setColor(.blue, atX: 1, y: 0)
  let png = try #require(bitmap.representation(using: .png, properties: [:]))
  #expect(picture.setData(png, forType: .png))
  let note = "  TODO:一行\n第二行 🍊 "
  #expect(
    board.writeObjects([shelfNote(note), link, local, picture, shelfNote(address.absoluteString)]))
  let version = board.changeCount
  #expect(ShelfContentBoard.canRead(board))
  let batch = try ShelfContentBoard.capture(board)
  #expect(board.changeCount == version && batch.files == nil)
  #expect(
    batch.byteCount == note.utf8.count + address.absoluteString.utf8.count * 2
      + file.absoluteString.utf8.count + png.count)
  board.clearContents()
  #expect(board.setString("下一次复制", forType: .string))
  let decoded = try await batch.decode()
  try #require(decoded.count == 5)
  #expect(decoded[0] == .content(.text(note)))
  #expect(decoded[1] == .content(.link(address)))
  #expect(decoded[2] == .file(file))
  #expect(decoded[3] == .content(try ShelfContent.image(png)))
  #expect(decoded[4] == decoded[1])
}

@Test @MainActor func shelfBoardRefusesInvalidPartWithoutFallingBackToText() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let malformed: [(NSPasteboard.PasteboardType, Data)] = [
    (.fileURL, Data("file://remote/tmp/item".utf8)), (.png, Data([1, 2])),
    (.URL, Data("javascript:alert(1)".utf8)), (.URL, Data("file:///tmp".utf8)),
    (.URL, Data("https://user:secret@example.invalid/".utf8)), (.string, Data([0xff])),
    (.string, Data("javascript:alert(2)".utf8)),
  ]
  for (type, bytes) in malformed {
    board.clearContents()
    let item = shelfNote("不应回退到文字")
    #expect(item.setData(bytes, forType: type))
    #expect(board.writeObjects([shelfNote("有效"), item]))
    do {
      _ = try await ShelfContentBoard.capture(board).decode()
      Issue.record("接受了不合法的 \(type.rawValue) 内容")
    } catch {}
  }
}

@Test @MainActor func shelfBoardPreflightRejectsSensitiveUnknownAndLargeBatches() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let secret = shelfNote("不可见")
  #expect(secret.setString("1", forType: .init("org.nspasteboard.ConcealedType")))
  #expect(board.writeObjects([shelfNote("正常"), secret]))
  #expect(!ShelfContentBoard.canRead(board))
  #expect(throws: ShelfIntakeError.protected) { try ShelfContentBoard.capture(board) }
  board.clearContents()
  let unknown = NSPasteboardItem()
  #expect(unknown.setData(Data([1]), forType: .init("example.unknown-type")))
  #expect(board.writeObjects([unknown, shelfNote("普通")]))
  #expect(!ShelfContentBoard.canRead(board))
  #expect(throws: ShelfIntakeError.unavailable) { try ShelfContentBoard.capture(board) }
  board.clearContents()
  #expect(board.writeObjects((0..<33).map { shelfNote(String($0)) }))
  #expect(!ShelfContentBoard.canRead(board))
  #expect(throws: ShelfIntakeError.unavailable) { try ShelfContentBoard.capture(board) }
  board.clearContents()
  let large = NSPasteboardItem()
  #expect(large.setData(Data(repeating: 0, count: 16 * 1024 * 1024), forType: .png))
  #expect(board.writeObjects([large, shelfNote("a")]))
  #expect(ShelfContentBoard.canRead(board))
  #expect(throws: ShelfIntakeError.unavailable) { try ShelfContentBoard.capture(board) }
}

@Test @MainActor func shelfBoardKeepsLargeFileOnlyDropsOnOriginalPath() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let files = (0..<33).map { root.appendingPathComponent(String($0)) }
  for file in files { try Data().write(to: file) }
  #expect(board.writeObjects(files as [NSURL]))
  #expect(ShelfContentBoard.canRead(board))
  let batch = try ShelfContentBoard.capture(board)
  #expect(batch.files == files && batch.byteCount == 0)
  #expect(try await batch.decode() == files.map(ShelfInput.file))
}

private final class BoardPromiseWriter: NSObject, NSFilePromiseProviderDelegate {
  func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String)
    -> String
  {
    "sample.txt"
  }

  nonisolated func filePromiseProvider(
    _ provider: NSFilePromiseProvider, writePromiseTo url: URL,
    completionHandler: @escaping ((any Error)?) -> Void
  ) {
    Issue.record("捕获与解码阶段不应请求交付文件")
    completionHandler(CocoaError(.fileWriteNoPermission))
  }
}

@Test @MainActor func shelfBoardPromiseSlotsPreserveMixedOrderWithoutDelivery() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let writer = BoardPromiseWriter()
  defer { withExtendedLifetime(writer) {} }
  let first = NSFilePromiseProvider(fileType: "public.plain-text", delegate: writer)
  let second = NSFilePromiseProvider(fileType: "public.png", delegate: writer)
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data([4]).write(to: file)
  defer { try? FileManager.default.removeItem(at: file) }
  let declared = ShelfContentBoard.types.map(\.rawValue)
  #expect(NSFilePromiseReceiver.readableDraggedTypes.allSatisfy { declared.contains($0) })
  try #require(
    board.writeObjects([shelfNote("before"), first, file as NSURL, second, shelfNote("after")]))
  let version = board.changeCount
  #expect(ShelfContentBoard.kind(board) == .content)
  let batch = try ShelfContentBoard.capture(board)
  try #require(batch.promises.count == 2 && batch.files == nil)
  #expect(batch.promises[0].receivers.flatMap(\.fileTypes) == ["public.plain-text"])
  #expect(batch.promises[1].receivers.flatMap(\.fileTypes) == ["public.png"])
  let decoded = try await batch.decode()
  #expect(
    decoded == [
      .content(.text("before")), .promise(0), .file(file), .promise(1), .content(.text("after")),
    ])
  #expect(board.changeCount == version)
}

@Test @MainActor func shelfBoardIncompletePromiseCannotBecomeTextOrHideRealFile() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let marker = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url")
  let incomplete = shelfNote("后备标题")
  try #require(incomplete.setString("unused", forType: marker))
  try #require(board.writeObjects([incomplete]))
  #expect(!ShelfContentBoard.canRead(board))
  #expect(throws: ShelfIntakeError.unavailable) { try ShelfContentBoard.capture(board) }
  board.clearContents()
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data([3]).write(to: file)
  defer { try? FileManager.default.removeItem(at: file) }
  let local = shelfNote("名称")
  try #require(local.setString(file.absoluteString, forType: .fileURL))
  try #require(local.setString("unused", forType: marker))
  try #require(board.writeObjects([local]))
  #expect(ShelfContentBoard.kind(board) == .files)
  let batch = try ShelfContentBoard.capture(board)
  #expect(batch.promises.isEmpty && batch.files == [file])
}

@Test @MainActor func shelfMixedIntakeRetainsExistingFileThroughBoardClear() async throws {
  let item = try ShelfAccess.materialize(.text("暂存内容"))
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  try #require(board.writeObjects([item.url as NSURL, shelfNote("附注")]))
  let batch = try ShelfContentBoard.capture(board)
  let grants = try batch.retainFiles(using: [item.url: item.access])
  board.clearContents()
  #expect(grants[item.url] === item.access)
  let inputs = try await batch.decode()
  #expect(inputs == [.file(item.url), .content(.text("附注"))])
  var shelf = Shelf()
  #expect(shelf.receive([item.url], retained: grants).added == 1)
  #expect(shelf.accesses[item.url] === item.access)
}

@Test func shelfContainerCheckFollowsLinkOutsideTemporaryDirectory() throws {
  let manager = FileManager.default
  let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try manager.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? manager.removeItem(at: folder) }
  let link = folder.appendingPathComponent("external")
  try manager.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/System"))
  #expect(ShelfAccess.insideContainer(folder))
  #expect(!ShelfAccess.insideContainer(link.appendingPathComponent("Library")))
}
