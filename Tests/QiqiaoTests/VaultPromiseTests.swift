import CryptoKit
import Foundation
import SQLite3
import Testing

@testable import Qiqiao

private struct PromiseArchive {
  let key = SymmetricKey(size: .bits256)
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var database: URL { root.appendingPathComponent("shelf.sqlite") }
  var vault: Vault { Vault(.shelf, directory: root, testKey: key) }

  func cleanup() { try? FileManager.default.removeItem(at: root) }

  // Simulate an old writer that did not apply the session-only policy.
  func insertLegacy(_ link: ShelfLink) throws {
    let id = UUID().uuidString
    let encoded = try PropertyListEncoder().encode(link)
    let sealed = try AES.GCM.seal(encoded, using: key, authenticating: Data("v1/shelf/\(id)".utf8))
    let payload = try #require(sealed.combined)
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    var query: OpaquePointer?
    defer { sqlite3_finalize(query) }
    guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
      sqlite3_prepare_v2(db, "INSERT INTO entries VALUES ('\(id)',0,?)", -1, &query, nil)
        == SQLITE_OK
    else { throw StoreError.write }
    try payload.withUnsafeBytes { data in
      defer { sqlite3_clear_bindings(query) }
      guard sqlite3_bind_blob(query, 1, data.baseAddress, Int32(data.count), nil) == SQLITE_OK,
        sqlite3_step(query) == SQLITE_DONE
      else { throw StoreError.write }
    }
  }
}

private func promiseFixture(in directory: ShelfPromiseDirectory) throws -> URL {
  let url = directory.url.appendingPathComponent("附件-\(UUID().uuidString).txt")
  try Data([1, 2, 3]).write(to: url)
  return url.standardizedFileURL
}

@Test func promisedAccessOwnsOnlyCheckedFileUntilLastConsumerReleasesIt() throws {
  let directory = try ShelfPromiseDirectory()
  defer { withExtendedLifetime(directory) {} }
  let url = try promiseFixture(in: directory)
  let outside = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data([7]).write(to: outside)
  defer { try? FileManager.default.removeItem(at: outside) }
  #expect(throws: (any Error).self) { _ = try ShelfAccess.promised(outside, in: directory) }
  #expect(try Data(contentsOf: outside) == Data([7]))

  func exportAfterTransfer() throws -> ShelfAccess {
    let access = try ShelfAccess.promised(url, in: directory)
    #expect(access.isPromised && access.owns(url) && !access.owns(outside))
    #expect(access.content == nil && access.contentBytes == 0)
    var deck = ShelfDeck()
    let first = deck.selected
    deck.shelf = Shelf(urls: [url], accesses: [url: access])
    try deck.create()
    let second = deck.selected
    try deck.select(first)
    try deck.transfer([url], to: second, copy: true)
    #expect(deck.pages[1].shelf.accesses[url] === access)
    deck.shelf = Shelf()
    try deck.select(second)
    let export = try #require(deck.shelf.accesses[url])
    deck.shelf = Shelf()
    return export
  }

  var consumer: ShelfAccess? = try exportAfterTransfer()
  #expect(consumer?.isPromised == true)
  #expect(try Data(contentsOf: url) == Data([1, 2, 3]))
  consumer = nil
  #expect(!FileManager.default.fileExists(atPath: url.path))
}

@Test func promisedStorageFiltersAllPagesEvenWhenSavingContent() async throws {
  let archive = PromiseArchive()
  defer { archive.cleanup() }
  try FileManager.default.createDirectory(at: archive.root, withIntermediateDirectories: false)
  let regular = archive.root.appendingPathComponent("regular.txt")
  try Data([9]).write(to: regular)
  let directory = try ShelfPromiseDirectory()
  let url = try promiseFixture(in: directory)
  let access = try ShelfAccess.promised(url, in: directory)
  let note = try ShelfAccess.materialize(.text("保留的文字"))
  var deck = ShelfDeck()
  let first = deck.selected
  deck.shelf = Shelf(urls: [url], accesses: [url: access])
  #expect(deck.snapshotForStorage(includingContent: true).files.isEmpty)
  try deck.create()
  let second = deck.selected
  let stale = directory.url.appendingPathComponent("已移除.txt")
  deck.shelf = Shelf(
    urls: [note.url, stale, regular], missing: [stale], accesses: [note.url: note.access])
  try deck.select(first)
  try deck.transfer([url], to: second, copy: true)
  let revision = deck.fileRevision
  let vault = archive.vault
  for include in [false, true] {
    let saved = deck.snapshotForStorage(includingContent: include)
    let expected = include ? [note.url, regular] : [regular]
    #expect(saved.files == expected && saved.missing.isEmpty)
    #expect(saved.layout?.items.map(\.urls) == [[], expected])
    #expect(saved.accesses[url] == nil && saved.layout?.selected == first)
    try await vault.save(saved)
    let reopened = try #require(try await archive.vault.load())
    #expect(reopened.files.count == expected.count && reopened.missing.isEmpty)
    #expect(reopened.layout?.items.first?.urls.isEmpty == true)
    #expect(reopened.files.last?.lastPathComponent == "regular.txt")
    if include {
      let key = try #require(reopened.files.first)
      #expect(reopened.accesses[key]?.content == .text("保留的文字"))
    }
  }
  #expect(deck.fileRevision == revision && deck.shelf.accesses[url] === access)
  #expect(try Data(contentsOf: url) == Data([1, 2, 3]))
}

@Test func promisedVaultRefusesRawPathsAliasesAndUnfilteredAccess() async throws {
  let archive = PromiseArchive()
  defer { archive.cleanup() }
  let vault = archive.vault
  try await vault.save(.init())
  let before = try Data(contentsOf: archive.database)
  let directory = try ShelfPromiseDirectory()
  let url = try promiseFixture(in: directory)
  let access = try ShelfAccess.promised(url, in: directory)
  let alias = archive.root.appendingPathComponent("alias")
  try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: url)
  let untouched = archive.root.appendingPathComponent("original.txt")
  try Data([4]).write(to: untouched)
  for file in [url, url.resolvingSymlinksInPath(), alias] {
    #expect(throws: (any Error).self) { _ = try ShelfLink.make(file) }
    await #expect(throws: StoreError.write) {
      try await vault.save(.init(files: [file], missing: [file]))
    }
  }
  await #expect(throws: StoreError.write) {
    try await vault.save(.init(files: [untouched], accesses: [untouched: access]))
  }
  #expect(try Data(contentsOf: archive.database) == before)
  try await vault.save(.init(files: [untouched]))
  #expect(try await archive.vault.load()?.files.first?.lastPathComponent == "original.txt")
}

@Test(arguments: [false, true])
func promisedVaultRejectsLegacyReferencesAndMovedBookmarks(moved: Bool) async throws {
  let archive = PromiseArchive()
  defer { archive.cleanup() }
  try await archive.vault.save(.init())
  let directory = try ShelfPromiseDirectory()
  let url = try promiseFixture(in: directory)
  let access = try ShelfAccess.promised(url, in: directory)
  defer { withExtendedLifetime(access) {} }
  let old = archive.root.appendingPathComponent("old.txt")
  let bookmark = try url.bookmarkData(
    options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
  let link = ShelfLink(url: moved ? old : url, bookmark: bookmark, scoped: false)
  try archive.insertLegacy(link)
  let before = try Data(contentsOf: archive.database)
  let reader = archive.vault
  await #expect(throws: StoreError.damaged) { _ = try await reader.load() }
  await #expect(throws: StoreError.damaged) { try await reader.save(.init()) }
  await #expect(throws: StoreError.changed) { try await reader.remove() }
  #expect(try Data(contentsOf: archive.database) == before)
}
