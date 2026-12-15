import AppKit
import CryptoKit
import Testing

@testable import Qiqiao

// Run alone so the largest archive and the independent SQLite reader have a measurable peak.
@Test(.enabled(if: ProcessInfo.processInfo.environment["QIQIAO_MIGRATION_CAPACITY"] == "1"))
func clipMigrationAtCapacity() async throws {
  for count in [History.capacity, 4] {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let board = ClipBoard(name: "测试", tint: .orange)
    let entries: [Clip] = (0..<count).map { index in
      let title = "样本-\(index)"
      let data =
        count == 4
        ? Data(repeating: UInt8(65 + index), count: History.byteLimit / 4) : Data(title.utf8)
      var entry = Clip(
        parts: [[NSPasteboard.PasteboardType.string.rawValue: data]],
        title: title, source: "示例", size: data.count)
      entry.pinned = true
      entry.boardID = board.id
      return entry
    }
    let start = ContinuousClock.now
    let original = History(entries: entries, boards: [board])
    let password = UUID().uuidString
    let url = root.appendingPathComponent("sample.qqclip")
    let archive = try ClipArchive.snapshot(original, boardID: nil)
    let encrypted = try ClipArchiveCipher.seal(archive, password: password)
    try ClipArchiveFile.write(encrypted, to: url)
    let exported = ContinuousClock.now
    let decoded = try ClipArchiveCipher.open(ClipArchiveFile.read(url), password: password)
    let merged = try ClipMerge(decoded, into: History())
    try #require(merged.added == count && merged.newBoards == 1 && merged.conflicts == 0)
    let repeated = try ClipMerge(decoded, into: merged.result)
    try #require(repeated.duplicates == count && repeated.added == 0 && repeated.newBoards == 0)
    let loaded = ContinuousClock.now
    let key = SymmetricKey(size: .bits256)
    let vault = Vault(.history, directory: root, testKey: key)
    try await vault.saveVerifiedHistory(
      LibrarySnapshot(clips: merged.result.entries, boards: merged.result.boards))
    let check = Vault(.history, directory: root, testKey: key)
    let result = try await check.load()
    let saved = try #require(result)
    try #require(saved.boards == [board] && saved.clips.count == count)
    let matches = zip(saved.clips, entries).allSatisfy { a, b in
      a.parts == b.parts && a.id == b.id && a.created == b.created && a.pinned
        && a.boardID == board.id
        && a.title == b.title && a.source == b.source && a.size == b.size
    }
    try #require(matches)
    let total = entries.reduce(0) { $0 + $1.size }
    print(
      "QQMIGRATE records=\(count) payload=\(total) archive=\(encrypted.count) duplicates=\(repeated.duplicates) export=\(start.duration(to: exported)) importAndRepeat=\(exported.duration(to: loaded)) saveVerifyReopen=\(loaded.duration(to: .now))"
    )
  }
}
