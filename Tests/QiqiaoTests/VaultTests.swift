import AppKit
import CryptoKit
import Foundation
import SQLite3
import Testing

@testable import Qiqiao

private struct Fixture {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let key = SymmetricKey(size: .bits256)
  func store(_ kind: CollectionKind = .history) -> Vault {
    Vault(kind, directory: dir, testKey: key)
  }
  func clean() { try? FileManager.default.removeItem(at: dir) }
  var historyURL: URL { dir.appendingPathComponent("history.sqlite") }

  // Inspect the stored version and encrypted payloads without invoking Vault's upgrade path.
  func historyRows(setting version: Int? = nil) throws -> (version: Int, rows: [String: Data]) {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    let mode = version == nil ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE
    guard sqlite3_open_v2(historyURL.path, &db, mode, nil) == SQLITE_OK else { throw StoreError.write }
    if let version, sqlite3_exec(db, "PRAGMA user_version=\(version)", nil, nil, nil) != SQLITE_OK {
      throw StoreError.write
    }
    let sql = "SELECT user_version,id,payload FROM pragma_user_version LEFT JOIN entries ON 1"
    var query: OpaquePointer?
    defer { sqlite3_finalize(query) }
    guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK,
      sqlite3_step(query) == SQLITE_ROW else { throw StoreError.damaged }
    let stored = Int(sqlite3_column_int(query, 0))
    var rows: [String: Data] = [:]
    var step: Int32
    repeat {
      if let id = sqlite3_column_text(query, 1), let bytes = sqlite3_column_blob(query, 2) {
        rows[String(cString: id)] = Data(bytes: bytes, count: Int(sqlite3_column_bytes(query, 2)))
      }
      step = sqlite3_step(query)
    } while step == SQLITE_ROW
    guard step == SQLITE_DONE else { throw StoreError.damaged }
    return (stored, rows)
  }
  func clip(_ s: String) -> Clip {
    Clip(
      parts: [["public.utf8-plain-text": Data(s.utf8)]], title: s, source: "source-test",
      size: s.utf8.count)
  }
}

@Test func historyVersionFollowsCapacityAndBoardsWithoutRewritingOlderClips() async throws {
  let f = Fixture()
  defer { f.clean() }
  let writer = f.store()
  var history = History(entries: (0..<100).map { f.clip("item-\($0)") })
  try await writer.save(.init(clips: history.entries))
  let small = try f.historyRows()
  #expect(small.version == 1 && small.rows.count == 100)
  let extra = f.clip("new")
  try #require(history.add(extra) == true)
  try await writer.save(.init(clips: history.entries))
  let large = try f.historyRows()
  #expect(large.version == 2 && large.rows.count == 101)
  #expect(large.rows.filter { $0.key != extra.id.uuidString } == small.rows)

  // A legacy writer could store more than 100 rows under version 1.
  #expect(try f.historyRows(setting: 1).version == 1)
  let reader = f.store()
  let restored = try #require(try await reader.load())
  #expect(restored.clips.map(\.id) == history.entries.map(\.id))
  let upgraded = try f.historyRows()
  #expect(upgraded.version == 2 && upgraded.rows == large.rows)
  history.entries.removeFirst()
  try await reader.save(.init(clips: history.entries))
  #expect(try f.historyRows().version == 1)
  let board = ClipBoard(name: "归档", tint: .mint)
  try #require(history.saveBoard(board) == true)
  try #require(history.file(history.entries[0], in: board.id) == true)
  try await reader.save(.init(clips: history.entries, boards: history.boards))
  let filed = try f.historyRows()
  #expect(filed.version == 3 && filed.rows["boards"] != nil)
  history.removeBoard(board.id)
  try await reader.save(.init(clips: history.entries, boards: history.boards))
  let plain = try f.historyRows()
  #expect(plain.version == 1 && plain.rows["boards"] == nil)
}

@MainActor @Test(arguments: [0, 4, 999])
func incompatibleHistoryPreservesSessionAndFileUntilReload(version: Int) async throws {
  let f = Fixture()
  defer { f.clean() }
  let board = ClipBoard(name: "保留", tint: .blue)
  let original = f.clip("archive")
  try await f.store().save(.init(clips: [original], boards: [board]))
  #expect(try f.historyRows(setting: version).version == version)
  let bytes = try Data(contentsOf: f.historyURL)
  let reader = f.store()
  await #expect(throws: StoreError.incompatible) { _ = try await reader.load() }
  await #expect(throws: StoreError.damaged) { try await reader.save(.init()) }
  await #expect(throws: StoreError.changed) { try await reader.remove() }
  #expect(try Data(contentsOf: f.historyURL) == bytes)

  let model = Model(historyStore: reader)
  let storage = model.historyStorage
  let session = f.clip("session")
  model.history.entries = [session]
  storage.restore(model)
  await storage.drain()
  #expect(storage.locked && !storage.enabled && storage.error.contains("请使用新版打开"))
  storage.enable(model)
  storage.disable(model)
  storage.update(model)
  await storage.drain()
  #expect(await !storage.installHistory(History(), model: model))
  #expect(model.history.entries.map(\.id) == [session.id])
  #expect(try Data(contentsOf: f.historyURL) == bytes)

  _ = try f.historyRows(setting: 3)
  storage.restore(model)
  await storage.drain()
  #expect(storage.enabled && !storage.locked && storage.error.isEmpty)
  let recovered = try #require(try await f.store().load())
  #expect(recovered.boards == [board] && recovered.clips.map(\.id) == [session.id, original.id])
}

@MainActor @Test(arguments: [false, true], [false, true])
func historySessionMergeKeepsPinnedIdentityAndPersistsFirstWrite(
  archivedStar: Bool, sessionStar: Bool
) async throws {
  let f = Fixture()
  defer { f.clean() }
  let board = ClipBoard(name: "常用", tint: .mint)
  var pinned = f.clip("same")
  pinned.pinned = true
  pinned.boardID = board.id
  pinned.starred = archivedStar
  let others = [f.clip("old-1"), f.clip("old-2")]
  try await f.store().save(.init(clips: [pinned] + others, boards: [board]))
  let before = try f.historyRows()
  let model = Model(historyStore: f.store())
  let new = f.clip("new")
  var duplicate = f.clip("same")
  duplicate.starred = sessionStar
  model.history.entries = [new, duplicate]
  model.historyStorage.restore(model)
  await model.historyStorage.drain()
  let ids = ([new, pinned] + others).map(\.id)
  #expect(model.history.entries.map(\.id) == ids)
  #expect(model.history.entries.first { $0.id == pinned.id }?.starred == (archivedStar || sessionStar))
  let saved = try #require(try await f.store().load())
  #expect(saved.clips.map(\.id) == ids && saved.boards == [board])
  let merged = try #require(saved.clips.first { $0.id == pinned.id })
  #expect(merged.pinned && merged.boardID == board.id && merged.created == duplicate.created)
  #expect(merged.starred == (archivedStar || sessionStar))
  let after = try f.historyRows()
  #expect(after.version == 3 && after.rows.count == 5)
  for item in others {
    #expect(before.rows[item.id.uuidString] == after.rows[item.id.uuidString])
  }
}

@MainActor @Test func historySessionBoardRequiresExplicitReloadBeforeSaving() async throws {
  let f = Fixture()
  defer { f.clean() }
  let disk = ClipBoard(name: "已保存", tint: .blue)
  let session = ClipBoard(name: "本次", tint: .orange)
  try await f.store().save(.init(boards: [disk]))
  let bytes = try Data(contentsOf: f.historyURL)
  let model = Model(historyStore: f.store())
  let storage = model.historyStorage
  model.history.boards = [session]
  storage.restore(model)
  await storage.drain()
  #expect(storage.locked && storage.conflict && model.history.boards == [session])
  #expect(try Data(contentsOf: f.historyURL) == bytes)
  storage.restore(model, replaceSession: true)
  await storage.drain()
  #expect(!storage.locked && !storage.conflict && model.history.boards == [disk])
  let item = f.clip("first after reload")
  model.history.entries = [item]
  await storage.drain()
  let saved = try #require(try await f.store().load())
  #expect(storage.error.isEmpty && saved.clips.map(\.id) == [item.id] && saved.boards == [disk])
  #expect(try f.historyRows().version == 3)
}

@Test func encryptedHistory() async throws {
  let f = Fixture()
  defer { f.clean() }
  let store = f.store()
  let first = f.clip("synthetic-plain-marker")
  let second = f.clip("other")
  try await store.save(.init(clips: [first, second]))
  var pinned = first
  pinned.pinned = true
  try await store.save(.init(clips: [second, pinned]))
  let bytes = try Data(contentsOf: f.dir.appendingPathComponent("history.sqlite"))
  #expect(bytes.range(of: Data(first.title.utf8)) == nil)
  let restored = try await f.store().load()
  #expect(restored?.clips.map(\.id) == [second.id, first.id])
  #expect(restored?.clips.last?.pinned == true)
  let later = try await f.store().load(now: Date().addingTimeInterval(31 * 86400))
  #expect(later?.clips.map(\.id) == [first.id])
  let again = try await f.store().load()
  #expect(again?.clips.count == 1)
}
@Test func wrongKeyCannotReplaceArchive() async throws {
  let f = Fixture()
  defer { f.clean() }
  let first = f.clip("sample")
  try await f.store().save(.init(clips: [first]))
  let other = Vault(.history, directory: f.dir, testKey: SymmetricKey(size: .bits256))
  await #expect(throws: (any Error).self) { _ = try await other.load() }
  await #expect(throws: (any Error).self) { try await other.save(.init()) }
  let actual = try await f.store().load()
  #expect(actual?.clips.first?.id == first.id)
}
@Test func shelfMoveAndDelete() async throws {
  let f = Fixture()
  defer { f.clean() }
  try FileManager.default.createDirectory(at: f.dir, withIntermediateDirectories: true)
  let original = f.dir.appendingPathComponent("before.txt")
  let new = f.dir.appendingPathComponent("after.txt")
  try Data("sample".utf8).write(to: original)
  let store = f.store(.shelf)
  try await store.save(.init(files: [original]))
  try FileManager.default.moveItem(at: original, to: new)
  let moved = try await f.store(.shelf).load()
  #expect(moved?.files.first?.lastPathComponent == "after.txt")
  try FileManager.default.removeItem(at: new)
  let gone = try await f.store(.shelf).load()
  #expect(gone?.missing.count == 1)
}
@Test(arguments: [false, true])
func duplicateShelfLinksClear(keepOthers: Bool) async throws {
  let f = Fixture()
  defer { f.clean() }
  try FileManager.default.createDirectory(at: f.dir, withIntermediateDirectories: true)
  let file = f.dir.appendingPathComponent("重复.txt")
  try Data("sample".utf8).write(to: file)
  // Two independent encrypted rows, one visible URL after bookmark resolution.
  let others = keepOthers ? ["二.txt", "一.txt"].map { f.dir.appendingPathComponent($0) } : []
  for url in others { try Data("keep".utf8).write(to: url) }
  try await f.store(.shelf).save(.init(files: [file] + others + [file]))
  try FileManager.default.removeItem(at: file)
  let session = f.store(.shelf)
  let restored = try #require(try await session.load())
  // Bookmark resolution can expand /var to /private/var.
  #expect(restored.files.map(\.lastPathComponent) == ([file] + others).map(\.lastPathComponent))
  #expect(restored.missing == [file])
  let retained = restored.files.filter { !restored.missing.contains($0) }
  try await session.save(.init(files: retained))
  let reopened = try #require(try await f.store(.shelf).load())
  #expect(reopened.files == retained)
  #expect(reopened.missing.isEmpty)
}

@Test func failedShelfSavePreservesRows() async throws {
  let f = Fixture()
  defer { f.clean() }
  let store = f.store(.shelf)
  try FileManager.default.createDirectory(at: f.dir, withIntermediateDirectories: true)
  let url = f.dir.appendingPathComponent("test.txt")
  try Data().write(to: url)
  try await store.save(.init(files: [url]))
  await #expect(throws: (any Error).self) {
    try await store.save(.init(files: [url, f.dir.appendingPathComponent("missing.txt")]))
  }
  let restored = try await f.store(.shelf).load()
  #expect(restored?.files.count == 1)
  try await store.remove()
  #expect(FileManager.default.fileExists(atPath: url.path))
}
@MainActor @Test func clipEditorNeverEntersArchiveAndExplicitReloadEndsSession() async throws {
  let f = Fixture()
  defer { f.clean() }
  let model = Model()
  let storage = Retention(.history, store: f.store())
  let source = f.clip("archive-original")
  model.history.entries = [source]
  model.clipEditor = ClipEditor(copy: source)
  guard case .text(let copy) = model.clipEditor else { Issue.record("未打开草稿"); return }
  copy.edits.replace("in-memory-only")
  model.select(.shelf)
  storage.enable(model)
  await storage.drain()
  let saved = try await f.store().load()
  #expect(saved?.clips.count == 1)
  #expect(saved?.clips.first?.parts == source.parts)
  #expect(model.clipEditor?.hasChanges == true)
  storage.restore(model, replaceSession: true)
  await storage.drain()
  #expect(storage.error.isEmpty)
  #expect(model.history.entries.first?.id == source.id)
  #expect(model.clipEditor == nil)
}

@MainActor @Test func latestWins() async throws {
  let f = Fixture()
  defer { f.clean() }
  let m = Model()
  let storage = Retention(.history, store: f.store())
  storage.update(m)
  await storage.drain()
  #expect(!FileManager.default.fileExists(atPath: f.dir.path))
  storage.enable(m)
  for i in 1...20 {
    m.history.entries = [f.clip(String(i))]
    storage.update(m)
  }
  await storage.drain()
  #expect(storage.error.isEmpty)
  let state = try await f.store().load()
  #expect(state?.clips.first?.title == "20")
  storage.disable(m)
  await storage.drain()
  #expect(m.history.entries.count == 1)
  let empty = try await f.store().load()
  #expect(empty == nil)
}

@Test func duplicateKeepsQueueIdentityAndNewSource() async throws {
  let f = Fixture()
  defer { f.clean() }
  let store = f.store()
  var h = History()
  let a = f.clip("重复复制")
  _ = h.add(a)
  try await store.save(.init(clips: h.entries))
  _ = h.add(Clip(parts: a.parts, title: a.title, source: "new", size: a.size))
  try await store.save(.init(clips: h.entries))
  let restored = try await f.store().load()
  #expect(restored?.clips.first?.id == a.id)
  #expect(restored?.clips.first?.source == "new")
}

@Test func explicitReselectionRestoresMissingEntry() throws {
  let f = Fixture()
  defer { f.clean() }
  try FileManager.default.createDirectory(at: f.dir, withIntermediateDirectories: true)
  let file = f.dir.appendingPathComponent("再次选择.txt").standardizedFileURL
  var shelf = Shelf(urls: [file], missing: [file])
  #expect(shelf.insert([file]) == 0)
  #expect(shelf.missing.contains(file))
  try Data("再次选择".utf8).write(to: file)
  #expect(shelf.insert([file, file]) == 1)
  #expect(shelf.urls == [file])
  #expect(shelf.missing.isEmpty)
}

@MainActor @Test func refreshMovedBookmarksAfterRestore() async throws {
  let f = Fixture()
  defer { f.clean() }
  try FileManager.default.createDirectory(at: f.dir, withIntermediateDirectories: true)
  let before = f.dir.appendingPathComponent("一.txt")
  let after = f.dir.appendingPathComponent("二.txt")
  try Data("data".utf8).write(to: before)
  try await f.store(.shelf).save(.init(files: [before]))
  try FileManager.default.moveItem(at: before, to: after)
  let m = Model()
  let storage = Retention(.shelf, store: f.store(.shelf))
  storage.restore(m)
  await storage.drain()
  #expect(m.shelf.urls.first?.lastPathComponent == "二.txt")
  #expect(storage.error.isEmpty)
  let reloaded = try await f.store(.shelf).load()
  #expect(reloaded?.refreshBookmarks == false)
  #expect(reloaded?.missing.isEmpty == true)
}
@Test func legacyShelfLinkRemainsReadable() throws {
  struct Old: Codable {
    let url: URL
    let bookmark: Data
  }
  let f = Fixture()
  defer { f.clean() }
  try FileManager.default.createDirectory(at: f.dir, withIntermediateDirectories: true)
  let file = f.dir.appendingPathComponent("legacy")
  try Data("old".utf8).write(to: file)
  let bytes = try PropertyListEncoder().encode(Old(url: file, bookmark: file.bookmarkData()))
  let link = try PropertyListDecoder().decode(ShelfLink.self, from: bytes)
  #expect(link.scoped == nil)
  #expect(link.resolve()?.url.lastPathComponent == "legacy")
}

@Test func vaultLocationsPreserveOnlyKnownLegacyStores() throws {
  let f = Fixture()
  defer { f.clean() }
  let preview = VaultLocation(.history, root: f.dir, bundle: "local.qiqiao.preview")
  let probe = VaultLocation(.history, root: f.dir, bundle: "local.qiqiao.sandboxprobe")
  #expect(preview.directory != probe.directory)
  try FileManager.default.createDirectory(at: preview.directory, withIntermediateDirectories: true)
  try Data().write(to: preview.directory.appendingPathComponent("history.sqlite"))
  #expect(
    VaultLocation(.history, root: f.dir, bundle: "local.qiqiao.sandboxprobe").directory
      == preview.directory)
  #expect(
    VaultLocation(.shelf, root: f.dir, bundle: "local.qiqiao.sandboxprobe").directory == probe.directory
  )
  #expect(VaultLocation(.history, root: f.dir, bundle: "example.other").directory != preview.directory)
  try FileManager.default.createDirectory(at: probe.directory, withIntermediateDirectories: true)
  try Data().write(to: probe.directory.appendingPathComponent("history.sqlite"))
  #expect(
    VaultLocation(.history, root: f.dir, bundle: "local.qiqiao.sandboxprobe").directory
      == probe.directory)
}

@MainActor @Test(arguments: [false, true])
func damagedStoreLocksWithoutReplacingBytes(replace: Bool) async throws {
  let f = Fixture()
  defer { f.clean() }
  try FileManager.default.createDirectory(at: f.dir, withIntermediateDirectories: true)
  let url = f.dir.appendingPathComponent("history.sqlite")
  let bytes = Data("truncated synthetic archive".utf8)
  try bytes.write(to: url)
  let retention = Retention(.history, store: f.store())
  let model = Model()
  let item = f.clip("session only")
  model.history.entries = [item]
  model.clipEditor = ClipEditor(copy: item)
  guard case .text(let copy) = model.clipEditor else { Issue.record("未打开草稿"); return }
  copy.edits.replace("edited")
  retention.restore(model, replaceSession: replace)
  await retention.drain()
  #expect(model.clipEditor?.hasChanges == true)
  #expect(retention.locked)
  #expect(!retention.enabled)
  retention.enable(model)
  retention.disable(model)
  retention.update(model)
  await retention.drain()
  #expect(try Data(contentsOf: url) == bytes)
  #expect(model.history.entries.first?.title == "session only")
}

@Test func staleCopyCannotUndoChangesOrDeletion() async throws {
  let f = Fixture()
  defer { f.clean() }
  let first = f.store()
  let second = f.store()
  try await first.save(.init(clips: [f.clip("old")]))
  _ = try await second.load()
  try await first.save(.init(clips: [f.clip("new")]))
  await #expect(throws: StoreError.changed) { try await second.save(.init()) }
  await #expect(throws: StoreError.changed) { try await second.remove() }
  let current = try await second.load()
  #expect(current?.clips.first?.title == "new")
  try await first.remove()
  await #expect(throws: StoreError.changed) { try await second.save(.init(clips: [f.clip("old")])) }
  #expect(try await f.store().load() == nil)
}

@MainActor @Test func conflictRequiresExplicitReload() async throws {
  let f = Fixture()
  defer { f.clean() }
  let owner = f.store()
  try await owner.save(.init(clips: [f.clip("old")]))
  let second = Retention(.history, store: f.store())
  let m = Model()
  second.restore(m)
  await second.drain()
  try await owner.save(.init(clips: [f.clip("latest")]))
  m.history.entries = [f.clip("session")]
  second.update(m)
  await second.drain()
  #expect(second.locked && second.conflict)
  second.restore(m)
  await second.drain()
  #expect(m.history.entries.first?.title == "session")
  second.restore(m, replaceSession: true)
  await second.drain()
  #expect(!second.locked && !second.conflict)
  #expect(m.history.entries.map(\.title) == ["latest"])
}

@Test func firstSaveConflictPreservesOtherStore() async throws {
  let f = Fixture()
  defer { f.clean() }
  let first = f.store()
  let second = f.store()
  #expect(try await first.load() == nil)
  #expect(try await second.load() == nil)
  try await first.save(.init(clips: [f.clip("new")]))
  await #expect(throws: StoreError.changed) { try await second.save(.init()) }
  #expect(try await second.load()?.clips.first?.title == "new")
}

@Test func largeVaultRowsKeepOriginalFormatAndRollBackUnverifiedEdits() async throws {
  let f = Fixture()
  defer { f.clean() }
  let writer = f.store()
  let type = NSPasteboard.PasteboardType.string.rawValue
  let bytes = Data(repeating: 65, count: 9 << 20)
  let large = Clip(parts: [[type: bytes]], title: "large", source: "test", size: bytes.count, pinned: true)
  let small = f.clip("short")
  try #require(large.compactText != nil)
  try await writer.saveVerifiedHistory(.init(clips: [small, large]))
  let before = try f.historyRows()
  // A v1 decoder must still see the original parts, without knowing about
  // either compact text or the incremental SQLite write.
  struct Original: Decodable { let parts: [Clip.Part] }
  let id = large.id.uuidString
  let sealed = try #require(before.rows[id])
  let payload = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: f.key,
    authenticating: Data("v1/history/\(id)".utf8))
  let decoded = try PropertyListDecoder().decode(Original.self, from: payload)
  #expect(before.version == 1 && decoded.parts == [[type: bytes]])

  let editor = f.store()
  var snapshot = try #require(await editor.load())
  try #require(snapshot.clips.map(\.id) == [small.id, large.id])
  snapshot.clips.reverse()
  snapshot.clips[0].nickname = "重排"
  // The second row retains the same stamp but no longer matches its data.
  // This is detected after the large row was rewritten in the transaction.
  snapshot.clips[1] = small.replacing(parts: [[type: Data("other".utf8)]], title: small.title, size: small.size)
  let invalid = snapshot
  await #expect(throws: StoreError.write) { try await editor.saveVerifiedHistory(invalid) }
  #expect(try f.historyRows().rows == before.rows)
  let intact = try #require(await f.store().load())
  #expect(intact.clips.map(\.id) == [small.id, large.id])
  #expect(intact.clips.last?.nickname == nil && intact.clips.last?.compactText?.matches(bytes) == true)

  snapshot.clips[1] = small
  try await editor.saveVerifiedHistory(snapshot)
  let saved = try #require(await f.store().load())
  #expect(saved.clips.map(\.id) == [large.id, small.id])
  #expect(saved.clips.first?.nickname == "重排" && saved.clips.first?.compactText?.matches(bytes) == true)
  #expect(try f.historyRows().rows[small.id.uuidString] == before.rows[small.id.uuidString])
}

@Test(arguments: ["ABORT", "ROLLBACK"])
func historyRetryAfterLargeRollbackStillDetectsARealConflict(_ action: String) async throws {
  let f = Fixture()
  defer { f.clean() }
  let first = f.clip("one")
  try await f.store().save(.init(clips: [first]))
  let rejected = f.clip("fail")
  let trigger = """
    CREATE TRIGGER stop_item BEFORE INSERT ON entries WHEN NEW.id = '\(rejected.id.uuidString)'
    BEGIN SELECT RAISE(\(action), 'item rejected'); END
    """
  try {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    try #require(sqlite3_open(f.historyURL.path, &db) == SQLITE_OK)
    try #require(sqlite3_exec(db, trigger, nil, nil, nil) == SQLITE_OK)
  }()
  let editor = f.store()
  _ = try await editor.load()
  let before = try Data(contentsOf: f.historyURL)
  let bytes = Data(repeating: 65, count: 1 << 20)
  let large = Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: bytes]], title: "large",
                   source: "test", size: bytes.count)
  let batch = LibrarySnapshot(clips: [large, rejected])
  await #expect(throws: StoreError.write) { try await editor.save(batch) }
  #expect(try Data(contentsOf: f.historyURL) == before)
  let accepted = f.clip("second")
  let retry = LibrarySnapshot(clips: [accepted, first])
  try await editor.saveVerifiedHistory(retry)
  let other = f.store()
  let saved = try #require(await other.load())
  #expect(saved.clips.map(\.id) == [accepted.id, first.id])
  await #expect(throws: StoreError.write) { try await editor.save(batch) }
  _ = try await other.load()
  try await other.save(.init(clips: [first]))
  await #expect(throws: StoreError.changed) { try await editor.save(retry) }
  #expect(try await f.store().load()?.clips.map(\.id) == [first.id])
}

@Test func largeArchiveIncrementalSave() async throws {
  let f = Fixture()
  defer { f.clean() }
  let store = f.store()
  var clips = (0..<10_000).map { f.clip("样本 \($0)") }
  let start = ContinuousClock.now
  try await store.save(.init(clips: clips))
  let initial = start.duration(to: .now)
  clips.removeLast()
  clips.insert(f.clip("最新"), at: 0)
  let tick = ContinuousClock.now
  try await store.save(.init(clips: clips))
  let insert = tick.duration(to: .now)
  clips.remove(at: 40)
  clips.insert(clips.remove(at: 99), at: 0)
  clips[0].pinned = true
  try await store.save(.init(clips: clips))
  let load = ContinuousClock.now
  let loaded = try await f.store().load()
  print("QQVAULT initial", initial, "insert", insert, "restore", load.duration(to: .now))
  let sameOrder = loaded?.clips.map(\.id) == clips.map(\.id)
  #expect(sameOrder)
  #expect(loaded?.clips.first?.pinned == true)
}

@MainActor @Test func expirationWhileRunning() async throws {
  let f = Fixture()
  defer { f.clean() }
  let model = Model(historyStore: f.store())
  let first = f.clip("应清除")
  var favorite = f.clip("应保留")
  favorite.pinned = true
  model.history.entries = [first, favorite]
  model.queue.enqueue(first.id)
  model.queue.enqueue(favorite.id)
  model.historyStorage.enable(model)
  await model.historyStorage.drain()
  let deadline = try #require(first.expires)
  model.expireHistory(at: deadline.addingTimeInterval(-1))
  #expect(model.history.entries.count == 2)
  model.expireHistory(at: deadline)
  await model.historyStorage.drain()
  #expect(model.history.entries.map(\.id) == [favorite.id])
  #expect(model.queue.ids == [favorite.id])
  #expect(try await f.store().load()?.clips.map(\.id) == [favorite.id])
  #expect(
    await model.clipSearch.find(
      "应清除", entries: model.history.entries, generation: model.historyGeneration
    ).isEmpty)
  model.history.entries[0].pinned = false
  model.expireHistory(at: deadline.addingTimeInterval(1))
  await model.historyStorage.drain()
  #expect(try await f.store().load()?.clips.isEmpty == true)
}

@Test func boardMembership() async throws {
  let f = Fixture()
  let a = ClipBoard(name: " Work ", tint: .blue)
  let b = ClipBoard(name: "Home", tint: .mint)
  var h = History(entries: [f.clip("item1"), f.clip("item2")])
  #expect(h.saveBoard(a) == true)
  #expect(!h.saveBoard(.init(name: "wORK", tint: .pink)) == true)
  #expect(!h.saveBoard(.init(name: " ", tint: .purple)) == true)
  #expect(!h.saveBoard(.init(name: String(repeating: "大", count: 33), tint: .purple)) == true)
  #expect(h.saveBoard(b) == true)
  h.moveBoard(b.id, to: 0)
  #expect(h.boards == [b, a])
  let item = h.entries[0]
  #expect(!h.file(item, in: UUID()) == true)
  #expect(h.file(item, in: a.id) == true)
  #expect(h.add(f.clip("item1")) == true)
  #expect(h.entries[0].boardID == a.id && h.entries[0].pinned)
  var filter = ClipFilter()
  filter.stepBoard(h.boards, by: -1)
  #expect(filter.boardID == a.id)
  let request = ClipRequest(generation: 1, text: "item", criteria: filter)
  let page = await ClipSearch().page(request, entries: h.entries)
  #expect(page?.offsets == [0])
  filter.stepBoard(h.boards, by: 1)
  #expect(filter.boardID == b.id)
  h.entries[0].pinned = false
  #expect(h.entries[0].boardID == nil)
}

@Test func encryptedBoardMoves() async throws {
  let f = Fixture()
  defer { f.clean() }
  let store = f.store()
  let a = ClipBoard(name: "private-board-marker", tint: .pink)
  let b = ClipBoard(name: "B", tint: .orange)
  let item = f.clip("entry")
  var h = History(entries: [item], boards: [a, b])
  try await store.save(.init(boards: h.boards))
  let empty = try await f.store().load()
  #expect(empty?.boards == [a, b])
  #expect(h.file(item, in: a.id) == true)
  try await store.save(.init(clips: h.entries, boards: h.boards))
  let url = f.dir.appendingPathComponent("history.sqlite")
  let bytes = try Data(contentsOf: url)
  #expect(bytes.range(of: Data(a.name.utf8)) == nil)
  let orphan = LibrarySnapshot(clips: h.entries, boards: [b])
  await #expect(throws: (any Error).self) { try await store.save(orphan) }
  #expect(try Data(contentsOf: url) == bytes)
  #expect(h.file(item, in: b.id) == true)
  let renamed = ClipBoard(id: b.id, name: "New", tint: .yellow)
  #expect(h.saveBoard(renamed) == true)
  try await store.save(.init(clips: h.entries, boards: h.boards))
  let moved = try await f.store().load()
  #expect(moved?.boards == [a, renamed])
  #expect(moved?.clips.first?.boardID == b.id)
  h.removeBoard(b.id)
  try await store.save(.init(clips: h.entries, boards: h.boards))
  let after = try await f.store().load(now: Date().addingTimeInterval(31 * 86400))
  #expect(after?.boards == [a])
  #expect(after?.clips.first?.pinned == true && after?.clips.first?.boardID == nil)
}

@MainActor @Test func nativeColorVaultRoundTripPreservesAlphaAndRejectsConflictingText() async throws {
  let f = Fixture()
  defer { f.clean() }
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()
  try #require(board.writeObjects([NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 0.5)]))
  let clip = try #require(Clip.read(board, source: "fixture"))
  #expect(clip.title == "#FF800080" && clip.size == 13)
  try await f.store().save(.init(clips: [clip]))
  board.clearContents()
  let snapshot = try await f.store().load()
  let result = try #require(snapshot?.clips.first)
  try #require(result.restore(to: board))
  #expect(Clip.read(board, source: "again")?.parts == clip.parts)
  let data = try #require(board.data(forType: .color))
  for tag in [NSPasteboard.PasteboardType.string, .URL, .init("org.nspasteboard.ConcealedType")] {
    board.clearContents()
    let item = NSPasteboardItem()
    try #require(item.setData(data, forType: .color))
    try #require(item.setString("#FFFFFF", forType: tag))
    try #require(board.writeObjects([item]))
    #expect(Clip.read(board, source: "conflict") == nil)
  }
}

@MainActor @Test(arguments: [false, true])
func historyRestoreNeverEvictsRecordsWhenFull(pinned: Bool) async throws {
  let f = Fixture()
  defer { f.clean() }
  let rows = (0..<History.capacity).map { i in
    var item = f.clip("saved-\(i)")
    item.pinned = pinned
    return item
  }
  try await f.store().save(.init(clips: rows))
  let bytes = try Data(contentsOf: f.historyURL)
  let model = Model(historyStore: f.store())
  let incoming = f.clip("session")
  model.history.entries = [incoming]
  let storage = model.historyStorage
  storage.restore(model)
  await storage.drain()
  let sessionKept = model.history.entries.count == 1 && model.history.entries.first?.id == incoming.id
  let archiveKept = try Data(contentsOf: f.historyURL) == bytes
  #expect(storage.locked && storage.error.contains("容量"))
  #expect(model.needsSaveWarning)
  #expect(sessionKept)
  #expect(archiveKept)

  // Keep only a duplicate. At capacity the retry can now succeed without eviction.
  var duplicate = f.clip("saved-1")
  duplicate.pinned = true
  model.history.entries = [duplicate]
  storage.restore(model)
  await storage.drain()
  #expect(!storage.locked && storage.enabled && storage.error.isEmpty)
  #expect(!model.needsSaveWarning)
  let reloaded = try #require(try await f.store().load())
  #expect(reloaded.clips.count == History.capacity)
  #expect(reloaded.clips.first?.id == rows[1].id && reloaded.clips.first?.pinned == true)
  #expect(reloaded.clips.last?.id == rows.last?.id)
}

@MainActor @Test func historyRestoreRejectsDifferentContentWithSameID() async throws {
  let f = Fixture()
  defer { f.clean() }
  let saved = f.clip("saved")
  try await f.store().save(.init(clips: [saved]))
  let bytes = try Data(contentsOf: f.historyURL)
  let model = Model(historyStore: f.store())
  let new = f.clip("session")
  model.history.entries = [saved.replacing(parts: new.parts, title: new.title, size: new.size)]
  model.historyStorage.restore(model)
  await model.historyStorage.drain()
  #expect(model.historyStorage.locked && model.historyStorage.conflict)
  #expect(model.history.entries.count == 1 && model.history.entries.first?.parts == new.parts)
  let unchanged = try Data(contentsOf: f.historyURL) == bytes
  #expect(unchanged)
}

@Test func clipNicknameSurvivesSaveAndRepeatCopy() async throws {
  let f = Fixture()
  defer { f.clean() }
  let writer = f.store()
  var history = History(entries: [f.clip("unchanged")])
  try await writer.save(.init(clips: history.entries))
  history.entries[0].nickname = "常用回复"
  try await writer.save(.init(clips: history.entries))
  let saved = try #require(try await f.store().load())
  #expect(saved.clips.first?.nickname == "常用回复")
  #expect(history.add(f.clip("unchanged")) == true)
  #expect(history.entries.count == 1 && history.entries.first?.cardName == "常用回复")
  #expect(history.entries.first?.plainText == "unchanged")
}

@Test @MainActor func clipboardDefaultsSurviveRestartAndRespectExplicitChoices() async throws {
  let f = Fixture()
  defer { f.clean() }
  let name = "clipboard-defaults-" + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.setString("before-launch", forType: .string)
  func launch() async -> Model {
    let model = Model(historyStore: f.store(), clipDefaults: defaults)
    model.restoreClipboard(defaults, board: board)
    await model.historyStorage.drain()
    return model
  }

  let first = await launch()
  defer { first.record(false) }
  #expect(first.recording && first.historyStorage.enabled)
  try await Task.sleep(for: .milliseconds(150))
  #expect(first.history.entries.isEmpty)
  #expect(!FileManager.default.fileExists(atPath: f.historyURL.path))
  let sample = f.clip("new-copy")
  first.history.entries = [sample]
  await first.historyStorage.drain()
  first.record(false) // shutdown
  let second = await launch()
  defer { second.record(false) }
  #expect(second.recording && second.history.entries.first?.id == sample.id)
  second.setRecording(false)
  let paused = await launch()
  defer { paused.record(false) }
  #expect(!paused.recording && paused.history.entries.first?.id == sample.id)
  paused.historyStorage.disable(paused)
  await paused.historyStorage.drain()
  let session = await launch()
  defer { session.record(false) }
  #expect(!session.recording && !session.historyStorage.enabled && session.history.entries.isEmpty)
  session.historyStorage.enable(session)
  await session.historyStorage.drain()
  let saved = await launch()
  defer { saved.record(false) }
  #expect(saved.historyStorage.enabled && !saved.recording)
}

@Test @MainActor func timedClipboardPauseSurvivesRestart() async throws {
  let f = Fixture()
  defer { f.clean() }
  let name = "clipboard-timer-" + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let first = Model(historyStore: f.store(), clipDefaults: defaults)
  first.restoreClipboard(defaults, board: board)
  await first.historyStorage.drain()
  first.pauseRecording(seconds: 60)
  let until = try #require(first.resumeTime)
  first.record(false)
  let second = Model(historyStore: f.store(), clipDefaults: defaults)
  defer { second.record(false) }
  second.restoreClipboard(defaults, board: board)
  await second.historyStorage.drain()
  #expect(!second.recording && second.resumeTime == until)
}

@Test @MainActor func automaticHistoryPersistsNewCopiesOnly() async throws {
  let f = Fixture()
  defer { f.clean() }
  let name = "clipboard-copies-" + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.setString("before", forType: .string)
  let model = Model(historyStore: f.store(), clipDefaults: defaults)
  model.restoreClipboard(defaults, board: board)
  defer { model.record(false) }
  await model.historyStorage.drain()
  model.startWatching(board, trackForeground: true) { ("local.qiqiao.synthetic", "测试来源") }
  board.clearContents()
  try #require(board.setString("after-launch-only", forType: .string))
  for _ in 0..<50 where model.history.entries.isEmpty { try await Task.sleep(for: .milliseconds(40)) }
  await model.historyStorage.drain()
  model.setRecording(false)
  let snapshot = try await f.store().load()
  #expect(snapshot?.clips.map(\.title) == ["after-launch-only"])
  let bytes = try Data(contentsOf: f.historyURL)
  #expect(bytes.range(of: Data("after-launch-only".utf8)) == nil)
}

@Test @MainActor func explicitStarsSurviveFilingAndEncryptedUpdatesWithoutDuplicatingBoards() async throws {
  _ = NSApplication.shared
  let f = Fixture()
  defer { f.clean() }
  let store = f.store()
  let board = ClipBoard(name: "资料", tint: .blue)
  let model = Model()
  let first = f.clip("sample one")
  var legacy = f.clip("sample two")
  legacy.pinned = true
  model.history = History(entries: [first, legacy], boards: [board])
  #expect(model.history.file(first, in: board.id) == true)
  #expect(!model.history.entries[0].starred)
  #expect(model.history.entries[1].starred)
  let session = PickerSession(model: model, target: nil) {}
  await session.refresh(session.request)
  session.scope(starred: true)
  await session.refresh(session.request)
  #expect(session.rows.map(\.id) == [legacy.id])
  #expect(model.history.file(legacy, in: board.id) == true)
  session.scope(board.id)
  await session.refresh(session.request)
  #expect(session.rows.count == 2)
  try await store.save(.init(clips: model.history.entries, boards: [board]))
  #expect(session.organize(model.history.entries[0], .star(true)))
  try await store.save(.init(clips: model.history.entries, boards: [board]))
  let saved = try await f.store().load()
  #expect(saved?.clips.map(\.starred) == [true, true])
  session.scope(starred: true)
  session.query = "sample"
  await session.refresh(session.request)
  #expect(session.rows.count == 2)
  #expect(session.organize(model.history.entries[0], .star(false)))
  await session.refresh(session.request)
  #expect(session.rows.map(\.id) == [legacy.id])
  #expect(model.history.entries[0].boardID == board.id && model.history.entries[0].pinned)
  try await store.save(.init(clips: model.history.entries, boards: [board]))
  let reloaded = try await f.store().load()
  #expect(reloaded?.clips.map(\.starred) == [false, true])
  session.undoOrganization()
  #expect(model.history.entries[0].starred)
}
