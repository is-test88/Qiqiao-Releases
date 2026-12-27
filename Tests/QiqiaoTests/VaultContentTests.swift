import CryptoKit
import Foundation
import SQLite3
import Testing

@testable import Qiqiao

private struct ContentArchive {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let key = SymmetricKey(size: .bits256)
  var db: URL { root.appendingPathComponent("shelf.sqlite") }
  var vault: Vault { Vault(.shelf, directory: root, testKey: key) }
  func cleanup() { try? FileManager.default.removeItem(at: root) }

  func snapshot(_ values: [ShelfContent]) throws -> LibrarySnapshot {
    var snapshot = LibrarySnapshot()
    for value in values {
      let file = try ShelfAccess.materialize(value)
      snapshot.files.append(file.url)
      snapshot.accesses[file.url] = file.access
    }
    return snapshot
  }

  func version(after sql: String = "") throws -> Int32 {
    var handle: OpaquePointer?
    defer { sqlite3_close(handle) }
    var query: OpaquePointer?
    defer { sqlite3_finalize(query) }
    guard sqlite3_open_v2(db.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
      sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK,
      sqlite3_prepare_v2(handle, "PRAGMA user_version", -1, &query, nil) == SQLITE_OK,
      sqlite3_step(query) == SQLITE_ROW
    else { throw StoreError.write }
    return sqlite3_column_int(query, 0)
  }
}

@Test func vaultContentRestoresOriginalBytesIntoFreshFiles() async throws {
  let archive = ContentArchive()
  defer { archive.cleanup() }
  let marker = "private-shelf-\(UUID().uuidString)"
  let url = try #require(URL(string: "https://example.invalid/path?q=apple"))
  let image = try #require(
    Data(
      base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    ))
  let values: [ShelfContent] = [.text(marker), .link(url), try .image(image)]
  let original = try archive.snapshot(values)
  defer { withExtendedLifetime(original.accesses) {} }
  try await archive.vault.save(original)
  #expect(try archive.version() == 3)
  let db = try Data(contentsOf: archive.db)
  for token in [marker, url.absoluteString, original.files[0].lastPathComponent] {
    #expect(db.range(of: Data(token.utf8)) == nil)
  }
  try FileManager.default.removeItem(at: original.files[0])
  let reader = archive.vault
  let restored = try #require(try await reader.load())
  #expect(restored.layout == nil && restored.missing.isEmpty && !restored.refreshBookmarks)
  #expect(restored.files.count == values.count)
  #expect(Set(restored.files).isDisjoint(with: original.files))
  for (file, value) in zip(restored.files, values) {
    #expect(restored.accesses[file]?.content == value)
    let expected = try value.encodedFile()
    #expect(try Data(contentsOf: file) == expected)
  }
  await #expect(throws: StoreError.write) {
    try await reader.save(.init(files: restored.files))
  }
  #expect(try Data(contentsOf: archive.db) == db)
  try await reader.save(.init())
  #expect(try archive.version() == 1)
}

@Test func vaultContentRemapsSharedFilesAcrossMetadataEditsAndReopening() async throws {
  let archive = ContentArchive()
  defer { archive.cleanup() }
  let first = archive.vault
  try await first.save(.init())
  let staleWriter = archive.vault
  _ = try await staleWriter.load()
  let regular = archive.root.appendingPathComponent("file.txt")
  try Data([7]).write(to: regular)
  let entry = try ShelfAccess.materialize(.text("shared"))
  var deck = ShelfDeck()
  deck.shelf = Shelf(urls: [entry.url, regular], accesses: [entry.url: entry.access])
  let source = deck.selected
  try deck.create()
  let other = deck.selected
  try deck.select(source)
  try deck.transfer([entry.url], to: other, copy: true)
  try await first.save(deck.snapshot)
  #expect(try archive.version() == 3)
  await #expect(throws: StoreError.changed) { try await staleWriter.save(.init()) }

  let next = archive.vault
  let snapshot = try #require(try await next.load())
  var refreshed = try ShelfDeck(restoring: snapshot)
  let url = try #require(refreshed.shelf.urls.first)
  #expect(url != entry.url && refreshed.shelf.urls.count == 2)
  #expect(refreshed.pages[1].shelf.urls == [url])
  #expect(refreshed.pages[1].shelf.accesses[url] === refreshed.shelf.accesses[url])
  try refreshed.select(other)
  try await next.save(refreshed.snapshot)
  let readback = try #require(try await archive.vault.load())
  let reopened = try ShelfDeck(restoring: readback)
  #expect(reopened.selected == other && reopened.shelf.urls.count == 1)
  #expect(reopened.pages[0].shelf.urls.first == reopened.shelf.urls.first)
  #expect(reopened.shelf.accesses.values.first?.content == .text("shared"))
  try refreshed.close()
  try await next.save(refreshed.snapshot)
  #expect(try archive.version() == 3)
  refreshed.shelf = Shelf(urls: [regular])
  try refreshed.edit(name: "常用文件", pinned: false, list: nil, color: 1)
  try await next.save(refreshed.snapshot)
  #expect(try archive.version() == 2)
  #expect(try await archive.vault.load()?.layout?.items.first?.name == "常用文件")
  try refreshed.edit(name: "暂存架", pinned: false, list: nil, color: 0)
  try await next.save(refreshed.snapshot)
  #expect(try archive.version() == 1)
  try refreshed.reopen()
  try await next.save(refreshed.snapshot)
  #expect(try archive.version() == 3)
}

@Test(arguments: [
  "PRAGMA user_version=2", "PRAGMA user_version=1; DELETE FROM entries WHERE id='layout'",
  "PRAGMA user_version=4", "DELETE FROM entries WHERE id='layout'",
  "DELETE FROM entries WHERE ordinal=1", "UPDATE entries SET ordinal=1-ordinal WHERE ordinal>=0",
])
func vaultContentLocksDamagedOrUnsupportedStore(_ sql: String) async throws {
  let archive = ContentArchive()
  defer { archive.cleanup() }
  try await archive.vault.save(archive.snapshot([.text("a"), .text("b")]))
  _ = try archive.version(after: sql)
  let before = try Data(contentsOf: archive.db)
  let reader = archive.vault
  await #expect(throws: (any Error).self) { _ = try await reader.load() }
  await #expect(throws: StoreError.damaged) { try await reader.save(.init()) }
  await #expect(throws: StoreError.changed) { try await reader.remove() }
  #expect(try Data(contentsOf: archive.db) == before)
}

@Test(arguments: ["ABORT", "ROLLBACK"])
func shelfRetryAfterLargeRollbackStillDetectsARealConflict(_ action: String) async throws {
  let archive = ContentArchive()
  defer { archive.cleanup() }
  try await archive.vault.save(.init())
  let rejectLarge = """
    CREATE TRIGGER reject_large BEFORE INSERT ON entries
    WHEN NEW.id = 'layout' AND EXISTS (SELECT 1 FROM entries WHERE length(payload) > 700000)
    BEGIN SELECT RAISE(\(action), 'large item rejected'); END
    """
  try #require(archive.version(after: rejectLarge) == 1)
  let editor = archive.vault
  _ = try await editor.load()
  let before = try Data(contentsOf: archive.db)
  let big = try archive.snapshot([.text(String(repeating: "X", count: 1 << 20))])
  await #expect(throws: StoreError.write) { try await editor.save(big) }
  #expect(try Data(contentsOf: archive.db) == before)
  let short = try archive.snapshot([.text("retry")])
  try await editor.save(short)
  let other = archive.vault
  let restored = try #require(await other.load())
  #expect(restored.accesses.values.first?.content == .text("retry"))
  await #expect(throws: StoreError.write) { try await editor.save(big) }
  _ = try await other.load()
  try await other.save(.init())
  await #expect(throws: StoreError.changed) { try await editor.save(short) }
  #expect(try await archive.vault.load()?.files.isEmpty == true)
}

@Test func vaultContentRejectsOverBudgetAndRollsBackFailedUpgrade() async throws {
  let archive = ContentArchive()
  defer { archive.cleanup() }
  var deck = ShelfDeck()
  try deck.create()
  try await archive.vault.save(deck.snapshot)
  let beforeLimit = try Data(contentsOf: archive.db)
  let limitReader = archive.vault
  _ = try await limitReader.load()
  let bytes = ShelfContent.text(String(repeating: "x", count: 1024 * 1024))
  let tooLarge = try archive.snapshot(Array(repeating: bytes, count: 64) + [.text("!")])
  await #expect(throws: StoreError.write) { try await limitReader.save(tooLarge) }
  #expect(try Data(contentsOf: archive.db) == beforeLimit)
  let trigger = """
    CREATE TRIGGER fail_manifest BEFORE INSERT ON entries WHEN NEW.id='layout'
    BEGIN SELECT RAISE(ABORT,'manifest rejected'); END
    """
  #expect(try archive.version(after: trigger) == 2)
  let before = try Data(contentsOf: archive.db)
  let reader = archive.vault
  _ = try await reader.load()
  let small = try archive.snapshot([.text("valid")])
  await #expect(throws: StoreError.write) { try await reader.save(small) }
  #expect(try Data(contentsOf: archive.db) == before)
  #expect(try archive.version() == 2)
  #expect(try await archive.vault.load()?.layout == deck.snapshot.layout)
}

@MainActor @Test func shelfContentRetentionRequiresSeparateConsentAndCanRevokeIt() async throws {
  let archive = ContentArchive()
  defer { archive.cleanup() }
  let initial = Model()
  let state = Retention(.shelf, store: archive.vault)
  let session = try archive.snapshot([.text("仅留本次")])
  initial.deck = try ShelfDeck(restoring: session)
  try initial.deck.edit(name: "工作", pinned: false, list: true, color: 2)
  state.enable(initial)
  await state.drain()
  #expect(state.enabled && !state.includesContent && state.error.isEmpty)
  let references = try #require(try await archive.vault.load())
  #expect(references.files.isEmpty && references.layout?.items.first?.urls == [])
  #expect(try archive.version() == 2)
  state.includeContent(true, model: initial)
  await state.drain()
  #expect(state.includesContent && state.error.isEmpty)
  #expect(try archive.version() == 3)

  let next = Model()
  let restored = Retention(.shelf, store: archive.vault)
  restored.restore(next)
  await restored.drain()
  #expect(restored.enabled && restored.includesContent && next.deck.current.name == "工作")
  let file = try #require(next.shelf.urls.first)
  #expect(next.shelf.accesses[file]?.content == .text("仅留本次"))
  restored.includeContent(false, model: next)
  await restored.drain()
  #expect(!restored.includesContent && restored.enabled && restored.error.isEmpty)
  #expect(next.shelf.urls == [file] && FileManager.default.fileExists(atPath: file.path))
  #expect(try archive.version() == 2)
  let after = try #require(try await archive.vault.load())
  #expect(after.files.isEmpty && after.layout?.items.first?.name == "工作")
}
