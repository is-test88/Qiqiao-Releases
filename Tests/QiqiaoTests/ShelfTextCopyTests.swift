import AppKit
import Testing

@testable import Qiqiao

@MainActor private func withTextCopy(
  _ test: @MainActor (Model, NSPasteboard, URL) async throws -> Void
) async throws {
  let suite = "local.qiqiao.test.shelfTextCopy." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model(clipDefaults: defaults, menuDefaults: defaults)
  model.shelfActionRunner.services.board = { board }
  defer { model.shelfActionRunner.stop() }
  board.clearContents()
  try #require(board.setString("保留原内容", forType: .string))
  let file = root.appendingPathComponent("文件.txt")
  try Data("文件正文".utf8).write(to: file)
  model.shelf = Shelf(urls: [file])
  try await test(model, board, file)
}

@MainActor @Test func shelfTextCopyCombinesRequestedTextLinkAndFileInShelfOrder() async throws {
  try await withTextCopy { model, board, file in
    let web = try #require(URL(string: "https://example.org/a?q=1#part"))
    let link = try ShelfAccess.materialize(.link(web))
    let text = try ShelfAccess.materialize(.text("第一行\n第二行 🍊"))
    model.shelf = Shelf(urls: [file, text.url, link.url],
      accesses: [text.url: text.access, link.url: link.access])
    let requested = [link.url, file, text.url]
    let before = model.deck.snapshot
    #expect(model.canCopyShelfText(requested))
    model.copyShelfText(requested, origin: model.deck.selected, plain: false)
    #expect(model.shelfActionRunner.busy)
    await model.shelfActionRunner.wait()
    #expect(!model.shelfActionRunner.busy)
    #expect(board.string(forType: .string) == "文件正文\n第一行\n第二行 🍊\n" + web.absoluteString)
    #expect(board.data(forType: .fileURL) == nil)
    #expect(model.shelf.urls == before.files && model.deck.fileRevision == before.fileRevision)
    #expect(model.shelf.accesses[link.url] === link.access)
    #expect(model.shelf.accesses[text.url] === text.access)
  }
}

@MainActor @Test func shelfTextCopyPlainRemovesRichRepresentation() async throws {
  try await withTextCopy { model, board, file in
    let rich = file.deletingLastPathComponent().appendingPathComponent("rich.rtf")
    try Data(#"{\rtf1\ansi\b Bold\b0}"#.utf8).write(to: rich)
    model.shelf.urls.append(rich)
    let urls = [rich, file]
    #expect(model.canCopyShelfText(urls))
    for plain in [false, true] {
      let old = board.changeCount
      model.copyShelfText(urls, origin: model.deck.selected, plain: plain)
      #expect(model.shelfActionRunner.busy)
      await model.shelfActionRunner.wait()
      #expect(board.changeCount != old)
      #expect(board.string(forType: .string) == "文件正文\nBold")
      #expect((board.data(forType: .rtf) == nil) == plain)
      #expect(board.data(forType: .fileURL) == nil)
    }
  }
}

@MainActor @Test func shelfTextCopyRejectsWrongPageAndPageSwitchEvenWithSharedFile() async throws {
  try await withTextCopy { model, board, file in
    let first = model.deck.selected
    try model.deck.create()
    let second = model.deck.selected
    model.shelf = Shelf(urls: [file])
    let old = board.changeCount
    model.copyShelfText([file], origin: first, plain: true)
    await model.shelfActionRunner.wait()
    #expect(board.changeCount == old)
    model.copyShelfText([file], origin: second, plain: true)
    #expect(model.shelfActionRunner.busy)
    try model.deck.select(first)
    await model.shelfActionRunner.wait()
    #expect(model.deck.selected == first)
    #expect(board.changeCount == old)
    model.copyShelfText([file], origin: first, plain: true)
    #expect(model.shelfActionRunner.busy)
    try model.deck.select(second)
    try model.deck.select(first)
    await model.shelfActionRunner.wait()
    #expect(board.changeCount == old && board.string(forType: .string) == "保留原内容")
  }
}

@MainActor @Test func shelfTextCopyPreservesNewerPasteAndCanRetryAfterStop() async throws {
  try await withTextCopy { model, board, file in
    let runner = model.shelfActionRunner
    let origin = model.deck.selected
    model.copyShelfText([file], origin: origin, plain: true)
    #expect(runner.busy)
    board.clearContents()
    try #require(board.setString("用户刚复制的文字", forType: .string))
    let newer = board.changeCount
    await runner.wait()
    #expect(board.changeCount == newer && board.string(forType: .string) == "用户刚复制的文字")
    model.copyShelfText([file], origin: origin, plain: false)
    #expect(runner.busy)
    runner.stop()
    await runner.wait()
    #expect(!runner.busy && board.changeCount == newer)
    #expect(board.string(forType: .string) == "用户刚复制的文字")
    model.copyShelfText([file], origin: origin, plain: true)
    await runner.wait()
    #expect(board.string(forType: .string) == "文件正文")
  }
}

@MainActor @Test func shelfTextCopyNeverClearsPasteboardOnInvalidBatch() async throws {
  try await withTextCopy { model, board, file in
    let root = file.deletingLastPathComponent()
    let binary = root.appendingPathComponent("data.png")
    let malformed = root.appendingPathComponent("binary.txt")
    let missing = root.appendingPathComponent("missing.txt")
    let outsider = root.appendingPathComponent("outside.txt")
    try Data([0x89, 0x50, 0x4e, 0x47]).write(to: binary)
    try Data([0x00, 0x00, 0xff, 0x00]).write(to: malformed)
    try Data("架外文字".utf8).write(to: outsider)
    model.shelf = Shelf(urls: [file, binary, malformed, missing], missing: [missing])
    #expect(!model.canCopyShelfText([]))
    #expect(!model.canCopyShelfText([file, binary]))
    let old = board.changeCount
    for urls in [[], [file, file], [file, binary], [file, malformed], [file, missing], [file, outsider]] {
      model.copyShelfText(urls, origin: model.deck.selected, plain: true)
      await model.shelfActionRunner.wait()
      #expect(!model.shelfActionRunner.busy)
      #expect(board.changeCount == old && board.string(forType: .string) == "保留原内容")
    }
  }
}

@MainActor @Test func shelfNameListKeepsOrderAndDuplicatesButNeverCopiesDirectories() async throws {
  try await withTextCopy { model, board, file in
    model.select(.shelf)
    let root = file.deletingLastPathComponent()
    let copy = root.appendingPathComponent("另一份/文件.txt")
    let note = root.appendingPathComponent("两行\n备注.md")
    model.shelf = Shelf(urls: [file, note, copy])
    let origin = model.deck.selected
    let request = ShelfMenuRequest(model: model, origin: origin, selection: [copy, file, note])
    request.copyNames(in: model, pending: false)
    #expect(board.string(forType: .string) == "文件.txt\n两行 备注.md\n文件.txt")
    #expect(board.data(forType: .fileURL) == nil)
    #expect(model.shelf.urls == [file, note, copy])
    #expect(model.note == "已复制 3 个名称，每行一个")
    let written = board.changeCount
    model.shelf.urls.reverse()
    request.copyNames(in: model, pending: false)
    #expect(board.changeCount == written)
    let fresh = ShelfMenuRequest(model: model, origin: origin, selection: [copy])
    fresh.copyNames(in: model, pending: true)
    #expect(board.changeCount == written)
    let content = try ShelfAccess.materialize(.text("仅本次"))
    model.shelf = Shelf(urls: [file, content.url], accesses: [content.url: content.access])
    let mixed = ShelfMenuRequest(model: model, origin: origin, selection: [])
    mixed.copyNames(in: model, pending: false)
    #expect(board.changeCount == written)
    #expect(!model.note.hasPrefix("已复制"))
  }
}
