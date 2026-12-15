import Foundation
import Synchronization
import Testing

@testable import Qiqiao

@MainActor struct ShelfTrashSessionTests {
  private final class Fixture: Sendable {
    let root: URL
    let files: [URL]
    let calls = Mutex([URL]())

    init() throws {
      let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
      self.root = root
      files = ["first", "second", "third"].map {
        root.appendingPathComponent($0 + ".txt", isDirectory: false)
      }
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
      do {
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        for file in files { try Data(file.lastPathComponent.utf8).write(to: file) }
      } catch {
        try? FileManager.default.removeItem(at: root)
        throw error
      }
    }

    var bin: URL { root.appendingPathComponent("simulated", isDirectory: true) }
    var attempts: [URL] { calls.withLock { $0 } }

    func destination(_ file: URL) -> URL {
      bin.appendingPathComponent("renamed-" + file.lastPathComponent, isDirectory: false)
    }

    func move(_ file: URL) throws -> URL {
      guard files.contains(file) else { throw CocoaError(.fileWriteNoPermission) }
      calls.withLock { $0.append(file) }
      let target = destination(file)
      try FileManager.default.moveItem(at: file, to: target)
      return target
    }

    func verifyOriginals() throws {
      for file in files {
        let bytes = try Data(contentsOf: file)
        #expect(bytes == Data(file.lastPathComponent.utf8))
      }
      let remaining = try FileManager.default.contentsOfDirectory(atPath: bin.path)
      #expect(remaining.isEmpty)
    }
  }

  private func isolated(_ body: (Fixture, Model) async throws -> Void) async throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let model = Model()
    model.tab = .shelf
    let added = model.shelf.insert(fixture.files)
    try #require(added == fixture.files.count)
    try await body(fixture, model)
  }

  @Test func partialFailureKeepsFailedItemAndRestoresOnlySuccesses() async throws {
    try await isolated { fixture, model in
      let failed = fixture.files[1]
      let session = ShelfTrashSession(trash: { url in
        if url == failed { throw CocoaError(.fileWriteNoPermission) }
        return try fixture.move(url)
      })
      let page = model.deck.selected
      let pending = await session.prepare(fixture.files, on: page, model: model)
      let request = try #require(pending)
      #expect(request.urls == fixture.files)
      #expect(!session.busy && session.undoCount == 0 && fixture.attempts.isEmpty)
      try fixture.verifyOriginals()
      await session.confirm(request, model: model)
      let moved = fixture.files.filter { $0 != failed }
      #expect(Set(fixture.attempts) == Set(moved) && fixture.attempts.count == 2)
      #expect(model.shelf.urls == [failed])
      #expect(!session.busy && session.undoCount == 2 && !session.message.isEmpty)
      #expect(FileManager.default.fileExists(atPath: failed.path))
      for file in moved {
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let bytes = try Data(contentsOf: fixture.destination(file))
        #expect(bytes == Data(file.lastPathComponent.utf8))
      }
      await session.undo(model: model)
      try fixture.verifyOriginals()
      #expect(model.deck.selected == page)
      #expect(Set(model.shelf.urls) == Set(fixture.files) && model.shelf.urls.count == 3)
      #expect(!session.busy && session.undoCount == 0)
    }
  }

  @Test func consumedConfirmationCannotMoveARestoredFileAgain() async throws {
    try await isolated { fixture, model in
      let session = ShelfTrashSession(trash: { try fixture.move($0) })
      let first = fixture.files[0]
      let pending = await session.prepare([first], on: model.deck.selected, model: model)
      let request = try #require(pending)
      await session.confirm(request, model: model)
      try #require(session.undoCount == 1 && !model.shelf.urls.contains(first))
      await session.undo(model: model)
      try #require(model.shelf.urls.contains(first))
      await session.confirm(request, model: model)
      #expect(fixture.attempts == [first])
      #expect(!session.busy && session.undoCount == 0)
      try fixture.verifyOriginals()
      await session.undo(model: model)
      #expect(Set(model.shelf.urls) == Set(fixture.files) && model.shelf.urls.count == 3)
      try fixture.verifyOriginals()
    }
  }

  @Test func pageChangesInvalidatePendingConfirmationEvenAfterReturning() async throws {
    for switchBack in [false, true] {
      try await isolated { fixture, model in
        let session = ShelfTrashSession(trash: { try fixture.move($0) })
        let page = model.deck.selected
        let pending = await session.prepare(fixture.files, on: page, model: model)
        let request = try #require(pending)
        try model.deck.create()
        let other = model.deck.selected
        let inserted = model.shelf.insert(fixture.files)
        try #require(inserted == fixture.files.count)
        if switchBack { try model.deck.select(page) }
        await session.confirm(request, model: model)
        #expect(model.deck.selected == (switchBack ? page : other))
        #expect(model.deck.pages.allSatisfy { $0.shelf.urls == fixture.files })
        #expect(fixture.attempts.isEmpty && session.undoCount == 0 && !session.busy)
        try fixture.verifyOriginals()
      }
    }
  }

  @Test func emptySelectionDoesNotFallBackToAllFiles() async throws {
    try await isolated { fixture, model in
      let session = ShelfTrashSession(trash: { try fixture.move($0) })
      let pending = await session.prepare([], on: model.deck.selected, model: model)
      #expect(pending == nil)
      #expect(!session.busy && session.undoCount == 0 && fixture.attempts.isEmpty)
      #expect(model.shelf.urls == fixture.files)
      try fixture.verifyOriginals()
    }
  }

  @Test func ambiguousMoveStopsBatchAndNeverOffersUnverifiedUndo() async throws {
    try await isolated { fixture, model in
      let session = ShelfTrashSession { file in
        _ = try fixture.move(file)
        throw ShelfTrash.Failure.committed
      }
      let pending = await session.prepare(fixture.files, on: model.deck.selected, model: model)
      let request = try #require(pending)
      await session.confirm(request, model: model)
      await session.confirm(request, model: model)
      #expect(fixture.attempts == [fixture.files[0]])
      #expect(session.undoCount == 0 && session.message.contains("访达"))
      #expect(model.shelf.urls == Array(fixture.files.dropFirst()))
      #expect(FileManager.default.fileExists(atPath: fixture.destination(fixture.files[0]).path))
    }
  }

  @Test func conflictKeepsReceiptAcrossBatchesAndNeverOverwrites() async throws {
    try await isolated { fixture, model in
      let session = ShelfTrashSession { try fixture.move($0) }
      for file in fixture.files.prefix(2) {
        let pending = await session.prepare([file], on: model.deck.selected, model: model)
        let request = try #require(pending)
        await session.confirm(request, model: model)
      }
      let conflict = fixture.files[1]
      let bytes = Data("new".utf8)
      try bytes.write(to: conflict, options: .withoutOverwriting)
      await session.undo(model: model)
      #expect(try Data(contentsOf: conflict) == bytes)
      #expect(model.shelf.urls == [fixture.files[2]])
      #expect(session.undoCount == 1)
      try FileManager.default.moveItem(at: conflict, to: fixture.root.appendingPathComponent("new"))
      await session.undo(model: model)
      #expect(session.undoCount == 1)
      #expect(model.shelf.urls == Array(fixture.files.dropFirst()))
      await session.undo(model: model)
      #expect(session.undoCount == 0)
      #expect(model.shelf.urls == fixture.files)
      try fixture.verifyOriginals()
    }
  }
}
