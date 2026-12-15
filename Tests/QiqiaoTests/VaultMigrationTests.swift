import CryptoKit
import Foundation
import Testing

@testable import Qiqiao

private struct MigrationFixture {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let key = SymmetricKey(size: .bits256)
  let now = Date(timeIntervalSinceReferenceDate: 730_000_000.125)
  var vault: Vault { Vault(.history, directory: directory, testKey: key) }
  func clean() { try? FileManager.default.removeItem(at: directory) }

  func clip(_ text: String, id: UUID = UUID(), board: UUID? = nil) -> Clip {
    Clip(
      id: id, created: now, parts: [["public.utf8-plain-text": Data(text.utf8)]],
      title: "测试记录", source: "测试来源", size: text.utf8.count,
      pinned: board != nil, boardID: board)
  }
}

@Test func verifiedHistoryRoundTripsBoardsAndOrderedRows() async throws {
  let f = MigrationFixture()
  defer { f.clean() }
  let writer = f.vault
  let board = ClipBoard(name: "保留", tint: .mint)
  let other = ClipBoard(name: "空板", tint: .pink)
  let first = f.clip("first", board: board.id)
  let second = f.clip("second")
  let third = f.clip("third")
  try await writer.saveVerifiedHistory(.init(clips: [first, second], boards: [board]))
  // The new front row gets a negative ordinal. The boards row shares ordinal zero.
  let rows = [third, first, second]
  try await writer.saveVerifiedHistory(.init(clips: rows, boards: [other, board]))
  let restored = try #require(try await f.vault.load(now: f.now))
  #expect(restored.boards == [other, board])
  #expect(restored.clips.map(\.id) == rows.map(\.id))
  for (actual, expected) in zip(restored.clips, rows) {
    #expect(actual.created == expected.created)
    #expect(actual.parts == expected.parts)
    #expect(actual.source == expected.source)
    #expect(actual.title == expected.title)
    #expect(actual.size == expected.size)
    #expect(actual.pinned == expected.pinned)
    #expect(actual.boardID == expected.boardID)
  }
}

@Test func verifiedHistoryRejectsReusedStampAndRollsBackAllEdits() async throws {
  let f = MigrationFixture()
  defer { f.clean() }
  let writer = f.vault
  let board = ClipBoard(name: "原分组", tint: .blue)
  let original = f.clip("old", board: board.id)
  let retained = f.clip("keep")
  try await writer.save(.init(clips: [original, retained], boards: [board]))
  // Only the bytes differ. Stamp reuse skips the write while the same transaction
  // inserts a new row, removes "keep" and replaces the board.
  let collision = f.clip("new", id: original.id, board: board.id)
  let renamed = ClipBoard(id: board.id, name: "替换分组", tint: .orange)
  let incoming = LibrarySnapshot(clips: [f.clip("insert"), collision], boards: [renamed])
  await #expect(throws: StoreError.write) { try await writer.saveVerifiedHistory(incoming) }
  let restored = try #require(try await f.vault.load(now: f.now))
  #expect(restored.boards == [board])
  #expect(restored.clips.map(\.id) == [original.id, retained.id])
  #expect(restored.clips.first?.parts == original.parts)
}
