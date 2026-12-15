import CryptoKit
import Foundation
import Testing

@testable import Qiqiao

@MainActor private func withBarSession(
  _ test: @MainActor (Catalog, BarRetention, BarArchiveStore, URL) async throws -> Void
) async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let key = SymmetricKey(size: .bits256)
  let storage = BarRetention(store: BarArchiveStore(directory: folder, testKey: key))
  let catalog = Catalog(barStorage: storage)
  storage.restore(catalog)
  await storage.drain()
  try #require(storage.mode == .automatic && !storage.busy && !storage.hasArchive)
  #expect(!storage.needsSaveAttention)
  try await test(catalog, storage, BarArchiveStore(directory: folder, testKey: key), folder)
}

@MainActor @Test func barRetentionFirstEditCoalescesUndoAndDeletes() async throws {
  try await withBarSession { catalog, state, reader, folder in
    let hidden = BarRules(["arrOfForEverHidden": ["工具 >>> local.private"]])
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    catalog.barLibrary.change { _ = $0.add(name: "工作", rules: hidden) }
    await state.drain()
    #expect(state.hasArchive)
    #expect(try await reader.readLayouts()?.selected?.name == "工作")
    catalog.barLibrary.change { _ = $0.add(name: "旧", rules: hidden) }
    catalog.barLibrary.undo()
    catalog.barLibrary.change { _ = $0.add(name: "个人", rules: BarRules()) }
    let first = try #require(catalog.barLibrary.layouts.profiles.first)
    catalog.barLibrary.change { _ = $0.select(first.id) }
    await state.drain()
    #expect(state.mode == .automatic && !state.unsaved)
    let saved = try await reader.readLayouts()
    #expect(saved?.profiles.map(\.name) == ["工作", "个人"])
    #expect(saved?.selected == first)
    state.restore(catalog)
    await state.drain()
    #expect(!catalog.barLibrary.canUndo && catalog.barLibrary.layouts.selected == first)
    catalog.refreshBar(apps: { [] }, authorization: { .sandbox }) { _ in [] }
    #expect(catalog.rules.section("local.private") == .privateItems)
    state.erase()
    await state.drain()
    catalog.barLibrary.change { _ = $0.add(name: "新", rules: hidden) }
    #expect(try await reader.load() == nil)
    #expect(state.mode == .session && catalog.barLibrary.layouts.profiles.count == 3)
  }
}

@MainActor @Test func barRetentionConflictAndFutureDataPreserved() async throws {
  try await withBarSession { catalog, state, other, _ in
    _ = try await other.load()
    let future = try PropertyListSerialization.data(
      fromPropertyList: ["version": 999], format: .binary, options: 0)
    try await other.save(future)
    state.save(catalog.barLibrary.layouts)
    await state.drain()
    #expect(state.mode == .conflict && state.unsaved)
    #expect(state.needsSaveAttention)
    state.restore(catalog)
    await state.drain()
    #expect(state.mode == .blocked && state.blocksList)
    state.continueTemporarily()
    #expect(!state.blocksList)
    catalog.barLibrary.change { _ = $0.add(name: "本次", rules: BarRules()) }
    state.save(catalog.barLibrary.layouts)
    state.erase()
    #expect(try await other.load() == future)
  }
}

@MainActor @Test func barRetentionDamageAndRecovery() async throws {
  try await withBarSession { catalog, state, other, folder in
    state.save(catalog.barLibrary.layouts)
    await state.drain()
    let file = folder.appendingPathComponent("bar-profiles.v1")
    try Data([1, 2, 3]).write(to: file)
    state.restore(catalog)
    await state.drain()
    #expect(state.mode == .damaged && state.blocksList)
    #expect(state.needsSaveAttention)
    state.save(catalog.barLibrary.layouts)
    #expect(try Data(contentsOf: file) == Data([1, 2, 3]))
    state.erase()
    await state.drain()
    #expect(try await other.load() == nil)
    #expect(state.mode == .session && !state.blocksList)
  }
}

@MainActor @Test func barRetentionExplicitDisableSurvivesRelaunch() async throws {
  let id = UUID().uuidString
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id)
  let prefs = try #require(UserDefaults(suiteName: id))
  defer {
    prefs.removePersistentDomain(forName: id)
    try? FileManager.default.removeItem(at: folder)
  }
  let key = SymmetricKey(size: .bits256)
  func launch() async -> Catalog {
    let state = BarRetention(store: BarArchiveStore(directory: folder, testKey: key), preferences: prefs)
    let catalog = Catalog(barStorage: state)
    state.restore(catalog)
    await state.drain()
    return catalog
  }
  let first = await launch()
  first.barLibrary.change { _ = $0.add(name: "工作", rules: BarRules()) }
  await first.barStorage.drain()
  let restored = await launch()
  #expect(restored.barLibrary.layouts.selected?.name == "工作")
  restored.barStorage.erase()
  await restored.barStorage.drain()
  let session = await launch()
  #expect(session.barStorage.mode == .session)
  #expect(session.barStorage.needsSaveAttention)
  session.barLibrary.change { _ = $0.add(name: "临时", rules: BarRules()) }
  await session.barStorage.drain()
  #expect(!session.barStorage.hasArchive)
  session.barStorage.save(session.barLibrary.layouts)
  await session.barStorage.drain()
  let resumed = await launch()
  #expect(resumed.barStorage.mode == .automatic)
  #expect(!resumed.barStorage.needsSaveAttention)
  #expect(resumed.barLibrary.layouts.selected?.name == "临时")
}
