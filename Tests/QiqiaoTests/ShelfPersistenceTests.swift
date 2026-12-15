import CryptoKit
import Foundation
import Testing

@testable import Qiqiao

@Test @MainActor func shelfRelaunchPreservesSelectedAndExcludesClosed() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let key = SymmetricKey(size: .bits256)
  func storage() -> Retention {
    Retention(.shelf, store: Vault(.shelf, directory: root, testKey: key))
  }
  let sample = root.appendingPathComponent("sample")
  try Data([1]).write(to: sample)
  let link = try ShelfLink.make(sample)
  let file = try #require(link.resolve()?.url)
  #expect(try Data(contentsOf: file) == Data([1]))
  let original = Model()
  original.shelf = Shelf(urls: [file])
  let first = original.deck.selected
  try original.deck.create()
  let selected = original.deck.selected
  try original.deck.edit(name: "工作", pinned: true, list: false, color: 3)
  try original.deck.create()
  try original.deck.close()
  #expect(original.deck.canReopen)
  let writer = storage()
  writer.restore(original)
  await writer.drain()
  #expect(writer.enabled && !writer.includesContent)
  await writer.drain()
  #expect(writer.error.isEmpty)
  let next = Model()
  let reader = storage()
  reader.restore(next)
  await reader.drain()
  #expect(reader.enabled)
  #expect(next.deck.selected == selected)
  #expect(next.deck.snapshot.layout == original.deck.snapshot.layout)
  #expect(!next.deck.canReopen)
  #expect(!next.changeShelf(first) { try $0.close() })
  #expect(next.deck.selected == selected)
  try next.deck.edit(name: "工作", pinned: false, list: nil, color: 3)
  try next.deck.close()
  #expect(next.deck.snapshot.layout == nil)
  reader.update(next)
  await reader.drain()
  let saved = try await Vault(.shelf, directory: root, testKey: key).load()
  #expect(saved?.layout == nil)
  #expect(saved?.files == [file])
}

@Test @MainActor func shelfRestoreRequiresExplicitReplacementOfEditedSession() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = Vault(.shelf, directory: root, testKey: SymmetricKey(size: .bits256))
  try await store.save(LibrarySnapshot())
  let reader = Retention(.shelf, store: store)
  let model = Model()
  try model.deck.create()
  reader.restore(model)
  await reader.drain()
  #expect(reader.locked && reader.conflict)
  #expect(model.deck.pages.count == 2)
  reader.restore(model, replaceSession: true)
  await reader.drain()
  #expect(!reader.locked && model.deck.isDefaultPage)
}

@Test func shelfRestoresSharedReferenceAndFiltersMissingByPage() throws {
  let a = URL(fileURLWithPath: "/synthetic/a")
  let b = URL(fileURLWithPath: "/synthetic/b")
  var deck = ShelfDeck()
  deck.shelf = Shelf(urls: [b, a], missing: [b, a])
  try deck.create()
  deck.shelf = Shelf(urls: [a])
  let snapshot = deck.snapshot
  #expect(snapshot.files == [b, a])
  #expect(snapshot.missing == [b])
  let restored = try ShelfDeck(restoring: snapshot)
  #expect(restored.shelf.missing.isEmpty)
  #expect(restored.pages.first?.shelf.missing == [b])
  var corrupted = snapshot
  corrupted.files.reverse()
  #expect(throws: (any Error).self) { try ShelfDeck(restoring: corrupted) }
}

@Test func shelfReopenedNameStaysArchivableAtByteLimit() throws {
  var deck = ShelfDeck()
  let name = "a" + String(repeating: "\u{0301}", count: 127)
  try deck.edit(name: name, pinned: false, list: nil, color: 0)
  try deck.close()
  try deck.edit(name: name, pinned: false, list: nil, color: 0)
  try deck.reopen()
  #expect(deck.current.name != name)
  _ = try ShelfDeck(restoring: deck.snapshot)
}

@Test @MainActor func shelfFirstLaunchDefersArchiveUntilChange() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let key = SymmetricKey(size: .bits256)
  let vault = Vault(.shelf, directory: root, testKey: key)
  let storage = Retention(.shelf, store: vault)
  let model = Model()
  storage.restore(model)
  await storage.drain()
  #expect(storage.enabled && !storage.includesContent && storage.error.isEmpty)
  #expect(try await vault.load() == nil)
  try model.deck.create()
  storage.update(model)
  await storage.drain()
  let saved = try await Vault(.shelf, directory: root, testKey: key).load()
  #expect(saved?.layout == model.deck.snapshot.layout)
}
