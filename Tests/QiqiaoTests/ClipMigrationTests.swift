import AppKit
import CryptoKit
import Testing

@testable import Qiqiao

@MainActor struct ClipMigrationTests {
  private func wait(_ flow: ClipMigration) async throws {
    let end = ContinuousClock.now.advanced(by: .seconds(20))
    while flow.busy {
      try #require(ContinuousClock.now < end)
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  private func item(_ text: String) -> Clip {
    Clip(
      parts: [[NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)]],
      title: text, source: "测试", size: text.utf8.count)
  }

  @Test func clipMigrationCanBackUpCurrentHistoryWhileRestoreIsBlocked() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Vault(.history, directory: root, testKey: SymmetricKey(size: .bits256))
    try await store.save(.init(clips: [item("仅在原库")]))
    let database = root.appendingPathComponent("history.sqlite")
    let original = try Data(contentsOf: database)
    let model = Model(historyStore: store)
    let board = ClipBoard(name: "本次收藏", tint: .blue)
    var saved = item("本次收藏的文字")
    saved.pinned = true
    saved.boardID = board.id
    let other = item("未归板的文字")
    model.history = History(entries: [saved, other], boards: [board])
    model.historyStorage.restore(model)
    await model.historyStorage.drain()
    try #require(model.historyStorage.locked && model.historyStorage.conflict)

    let flow = model.clipMigration
    let url = root.appendingPathComponent("session.qqclip")
    let password = UUID().uuidString
    flow.begin(exporting: true)
    flow.password = password
    flow.confirmation = password
    flow.export(model, to: url)
    try await wait(flow)
    try #require(flow.applied)
    let backup = try ClipArchiveCipher.open(ClipArchiveFile.read(url), password: password)
    #expect(backup.entries.map(\.parts) == [saved.parts, other.parts])
    #expect(backup.boards == [board] && backup.entries.first?.boardID == board.id)
    #expect(model.historyStorage.locked && model.needsSaveWarning)
    #expect(model.history.entries.map(\.id) == [saved.id, other.id])
    #expect(try Data(contentsOf: database) == original)
  }

  @Test(arguments: [false, true])
  func clipMigrationPreviewRejectsStaleInputAndUndoRestoresArchive(saving: Bool) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let key = SymmetricKey(size: .bits256)
    let model = Model(historyStore: Vault(.history, directory: root, testKey: key))
    let flow = model.clipMigration
    let board = ClipBoard(name: "样本板", tint: .blue)
    var saved = item("保留颜色")
    saved.pinned = true
    saved.boardID = board.id
    model.history = History(entries: [saved, item("本次不导出")], boards: [board])
    let url = root.appendingPathComponent("sample.qqclip")
    let password = UUID().uuidString
    flow.begin(exporting: true, boardID: board.id)
    flow.password = password
    flow.confirmation = password
    flow.export(model, to: url)
    try await wait(flow)
    try #require(flow.applied)
    #expect(flow.password.isEmpty && flow.confirmation.isEmpty)
    let local = item("本机历史")
    model.history = History(entries: [local])
    if saving {
      model.historyStorage.enable(model)
      await model.historyStorage.drain()
      try #require(model.historyStorage.error.isEmpty)
    }
    flow.begin(exporting: false)
    flow.read(url)
    try await wait(flow)
    flow.password = password + "x"
    flow.unlock()
    try await wait(flow)
    #expect(flow.archive == nil && flow.password.isEmpty && !flow.message.isEmpty)
    flow.password = password
    flow.unlock()
    try await wait(flow)
    try #require(flow.archive?.entries.map(\.id) == [saved.id])
    flow.plan(model)
    try await wait(flow)
    #expect(flow.preview?.added == 1)
    #expect(model.history.entries.map(\.id) == [local.id])
    let recent = item("预览后新增")
    _ = model.history.add(recent)
    flow.apply(model)
    #expect(flow.preview == nil && !flow.applied)
    await model.historyStorage.drain()
    flow.plan(model)
    try await wait(flow)
    flow.apply(model)
    try await wait(flow)
    try #require(flow.applied && flow.canUndo)
    let expected = [recent.id, local.id, saved.id]
    #expect(model.history.entries.map(\.id) == expected)
    #expect(model.history.boards == [board])
    let check = Vault(.history, directory: root, testKey: key)
    let fromDisk = try await check.load()
    #expect(fromDisk?.clips.map(\.id) == (saving ? expected : nil))
    flow.undo(model)
    try await wait(flow)
    #expect(!flow.canUndo && model.history.boards.isEmpty)
    #expect(model.history.entries.map(\.id) == [recent.id, local.id])
    let restored = try await check.load()
    #expect(restored?.clips.map(\.id) == (saving ? [recent.id, local.id] : nil))
    flow.reset()
    #expect(!flow.active && flow.archive == nil && flow.preview == nil && flow.fileName.isEmpty)
  }
}
