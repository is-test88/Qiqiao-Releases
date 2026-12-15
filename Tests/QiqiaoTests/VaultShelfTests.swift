import CryptoKit
import Foundation
import SQLite3
import Testing

@testable import Qiqiao

private struct ShelfFixture {
  let root: URL
  let key = SymmetricKey(size: .bits256)
  var db: URL { root.appendingPathComponent("shelf.sqlite") }
  var store: Vault { Vault(.shelf, directory: root, testKey: key) }
  var a: URL { root.appendingPathComponent("fixture-a.txt") }
  var b: URL { root.appendingPathComponent("fixture-b.txt") }
  var layout: ShelfLayout {
    let first = ShelfLayout.Item(
      id: UUID(), name: "SyntheticShelf", pinned: true, list: false, color: 5, urls: [b, a])
    let second = ShelfLayout.Item(
      id: UUID(), name: "另一架", pinned: false, list: nil, color: 0, urls: [a, b])
    return ShelfLayout(items: [first, second], selected: second.id)
  }
  init() throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    // Match the system's bookmark spelling of /var and /private/var.
    root = try #require(try ShelfLink.make(folder).resolve()?.url)
    for file in [a, b] { try Data(file.lastPathComponent.utf8).write(to: file) }
  }
  func cleanup() { try? FileManager.default.removeItem(at: root) }
  func version(after sql: String = "") throws -> Int32 {
    var handle: OpaquePointer?
    defer { sqlite3_close(handle) }
    guard sqlite3_open_v2(db.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
      sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK
    else { throw StoreError.write }
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    guard sqlite3_prepare_v2(handle, "PRAGMA user_version", -1, &statement, nil) == SQLITE_OK,
      sqlite3_step(statement) == SQLITE_ROW
    else { throw StoreError.damaged }
    return sqlite3_column_int(statement, 0)
  }
}

@Test func vaultShelfVersionsAndEncryptedLayout() async throws {
  let f = try ShelfFixture()
  defer { f.cleanup() }
  let vault = f.store
  let layout = f.layout
  #expect(layout.files == [f.b, f.a])
  try await vault.save(.init(files: layout.files))
  #expect(try f.version() == 1)
  #expect(try await f.store.load()?.layout == nil)
  try await vault.save(.init(files: layout.files, layout: layout))
  #expect(try f.version() == 2)
  let bytes = try Data(contentsOf: f.db)
  for text in ["SyntheticShelf", f.a.lastPathComponent, layout.selected.uuidString] {
    #expect(bytes.range(of: Data(text.utf8)) == nil)
  }
  let restored = try #require(try await f.store.load())
  #expect(restored.layout == layout)
  #expect(restored.files == layout.files)
  var single = layout
  single.items.removeFirst()
  single.items[0].urls = []
  single.items[0].list = true
  try await vault.save(.init(layout: single))
  #expect(try f.version() == 2)
  #expect(try await f.store.load()?.layout == single)
  try await vault.save(.init(files: [f.a]))
  #expect(try f.version() == 1)
  let legacy = try #require(try await f.store.load())
  #expect(legacy.layout == nil && legacy.files == [f.a])
}

@Test func vaultShelfRejectsInvalidMetadataBeforeReplacement() async throws {
  let f = try ShelfFixture()
  defer { f.cleanup() }
  let vault = f.store
  let valid = f.layout
  try await vault.save(.init(files: valid.files, layout: valid))
  let before = try Data(contentsOf: f.db)
  func invalid(_ edit: (inout ShelfLayout) -> Void) -> ShelfLayout {
    var value = valid
    edit(&value)
    return value
  }
  var bad = [
    invalid { $0.items = [] }, invalid { $0.selected = UUID() },
    invalid { $0.items.append($0.items[0]) },
    invalid { $0.items[0].color = -1 }, invalid { $0.items[0].color = 6 },
    invalid { $0.items[0].urls.append(f.a) },
    invalid { $0.items[0].urls = [URL(string: "https://example.invalid/")!] },
    invalid { $0.items[0].urls.reverse() },
    invalid { value in
      for i in 2...32 {
        value.items.append(
          .init(id: UUID(), name: String(i), pinned: false, list: nil, color: 0, urls: []))
      }
    },
  ]
  for name in [
    "", " ", "带\n换行", "带\u{2028}换行", "syntheticshelf", String(repeating: "甲", count: 33),
  ] {
    bad.append(invalid { $0.items[1].name = name })
  }
  for value in bad {
    #expect(!ShelfLayout.valid(value, files: valid.files))
    await #expect(throws: StoreError.write) {
      try await vault.save(.init(files: valid.files, layout: value))
    }
  }
  #expect(try Data(contentsOf: f.db) == before)
}

@Test(arguments: [
  "DELETE FROM entries WHERE id='layout'", "DELETE FROM entries WHERE ordinal=1",
  "UPDATE entries SET ordinal=1-ordinal WHERE ordinal>=0",
  "UPDATE entries SET payload=zeroblob(64) WHERE id='layout'",
])
func vaultShelfDamagedMetadataStopsWriting(_ sql: String) async throws {
  let f = try ShelfFixture()
  defer { f.cleanup() }
  let layout = f.layout
  try await f.store.save(.init(files: layout.files, layout: layout))
  #expect(try f.version(after: sql) == 2)
  let before = try Data(contentsOf: f.db)
  let reader = f.store
  await #expect(throws: (any Error).self) { _ = try await reader.load() }
  await #expect(throws: StoreError.damaged) { try await reader.save(.init()) }
  await #expect(throws: StoreError.changed) { try await reader.remove() }
  #expect(try Data(contentsOf: f.db) == before)
}

@Test(arguments: [false, true]) func vaultShelfMovedSharedLink(merge: Bool) async throws {
  let f = try ShelfFixture()
  defer { f.cleanup() }
  let layout = f.layout
  try await f.store.save(.init(files: layout.files, layout: layout))
  let next = merge ? f.b : f.root.appendingPathComponent("新文件.txt")
  try FileManager.default.removeItem(at: f.b)
  try FileManager.default.moveItem(at: f.a, to: next)
  let vault = f.store
  let result = try #require(try await vault.load())
  let restored = try #require(result.layout)
  #expect(result.refreshBookmarks)
  #expect(result.files == (merge ? [next] : [f.b, next]))
  #expect(result.missing == (merge ? [] : [f.b]))
  #expect(restored.items[0].urls == result.files)
  #expect(restored.items[1].urls == (merge ? [next] : [next, f.b]))
  #expect(restored.selected == layout.selected)
  try await vault.save(result)
  let reopened = try #require(try await f.store.load())
  #expect(reopened.layout == restored)
  #expect(reopened.missing == result.missing)
}

extension ShelfFixture {
  func encryptedFiles() throws -> [Data] {
    var handle: OpaquePointer?
    defer { sqlite3_close(handle) }
    var query: OpaquePointer?
    defer { sqlite3_finalize(query) }
    let sql = "SELECT payload FROM entries WHERE id != 'layout' ORDER BY ordinal"
    guard sqlite3_open_v2(db.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
      sqlite3_prepare_v2(handle, sql, -1, &query, nil) == SQLITE_OK
    else { throw StoreError.damaged }
    var rows = [Data]()
    while true {
      let status = sqlite3_step(query)
      if status == SQLITE_DONE { return rows }
      guard status == SQLITE_ROW, let bytes = sqlite3_column_blob(query, 0)
      else { throw StoreError.damaged }
      rows.append(Data(bytes: bytes, count: Int(sqlite3_column_bytes(query, 0))))
    }
  }
}

@Test func vaultShelfMetadataWithoutAccessibleFiles() async throws {
  let f = try ShelfFixture()
  defer { f.cleanup() }
  var layout = f.layout
  let vault = f.store
  var snapshot = LibrarySnapshot(files: layout.files, fileRevision: UUID())
  try await vault.save(snapshot)
  let rows = try f.encryptedFiles()
  #expect(rows.count == 2)
  try FileManager.default.removeItem(at: f.a)
  // The volume disappeared after the last successful save. Don't require a
  // fresh bookmark merely to upgrade the layout or change the selected shelf.
  snapshot.layout = layout
  try await vault.save(snapshot)
  #expect(try f.version() == 2)
  layout.selected = layout.items[0].id
  snapshot.layout = layout
  try await vault.save(snapshot)
  #expect(try f.encryptedFiles() == rows)

  let afterRestart = f.store
  var restored = try #require(try await afterRestart.load())
  #expect(restored.layout == layout && restored.missing == [f.a])
  try FileManager.default.removeItem(at: f.b)
  layout.items[0].name = "修改名称"
  restored.layout = layout
  try await afterRestart.save(restored)
  layout.items[1].pinned.toggle()
  restored.layout = layout
  try await afterRestart.save(restored)
  #expect(try f.encryptedFiles() == rows)
  let checked = try #require(try await f.store.load())
  #expect(checked.layout == layout && checked.missing == Set(layout.files))
  restored.layout = nil
  try await afterRestart.save(restored)
  #expect(try f.version() == 1)
  #expect(try f.encryptedFiles() == rows)
  #expect(try await f.store.load()?.missing == Set(layout.files))
}

@Test func vaultShelfDoesNotReuseAfterReauthorizationOrRefresh() async throws {
  let f = try ShelfFixture()
  defer { f.cleanup() }
  let vault = f.store
  let layout = f.layout
  var snapshot = LibrarySnapshot(files: layout.files, layout: layout, fileRevision: UUID())
  try await vault.save(snapshot)
  var rows = try f.encryptedFiles()
  snapshot.fileRevision = UUID()
  snapshot.layout?.items[0].pinned.toggle()
  try await vault.save(snapshot)
  #expect(try f.encryptedFiles() != rows)
  rows = try f.encryptedFiles()
  snapshot.refreshBookmarks = true
  snapshot.layout?.items[0].color = 3
  try await vault.save(snapshot)
  #expect(try f.encryptedFiles() != rows)
  rows = try f.encryptedFiles()
  snapshot.refreshBookmarks = false
  snapshot.missing.insert(f.a)
  snapshot.layout?.items[0].color = 2
  try await vault.save(snapshot)
  #expect(try f.encryptedFiles() != rows)
}

@Test func vaultShelfMissingBeforeFirstSaveDoesNotBindReplacement() async throws {
  let f = try ShelfFixture()
  defer { f.cleanup() }
  let vault = f.store
  try await vault.save(.init(files: [f.b]))

  // Only b already has a bookmark. A new file now occupies a's old path.
  let moved = f.root.appendingPathComponent("moved.txt")
  try FileManager.default.moveItem(at: f.b, to: moved)
  try FileManager.default.moveItem(at: f.a, to: f.root.appendingPathComponent("original.txt"))
  try Data("replacement".utf8).write(to: f.a)
  let layout = f.layout
  try await vault.save(.init(files: layout.files, missing: [f.a, f.b], layout: layout))

  let reader = f.store
  var restored = try #require(try await reader.load())
  #expect(restored.files == [moved, f.a])
  #expect(restored.missing == [f.a])
  #expect(restored.accesses[f.a] == nil)
  try await reader.save(restored)
  #expect(try await f.store.load()?.missing == [f.a])

  // Explicitly accepting the new file permits creating a fresh bookmark.
  restored.missing.remove(f.a)
  restored.fileRevision = UUID()
  try await reader.save(restored)
  let accepted = try #require(try await f.store.load())
  #expect(accepted.files == [moved, f.a])
  #expect(accepted.missing.isEmpty)
}

@Test func vaultShelfMetadataCannotOverwriteNewerRevision() async throws {
  let f = try ShelfFixture()
  defer { f.cleanup() }
  let layout = f.layout
  let vault = f.store
  var snapshot = LibrarySnapshot(files: layout.files, layout: layout, fileRevision: UUID())
  try await vault.save(snapshot)
  let other = f.store
  var newer = try #require(try await other.load())
  newer.layout?.items[0].name = "新版本"
  try await other.save(newer)
  snapshot.layout?.items[0].pinned.toggle()
  await #expect(throws: StoreError.changed) { try await vault.save(snapshot) }
  #expect(try await f.store.load()?.layout == newer.layout)
}
