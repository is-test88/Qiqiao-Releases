import Foundation
import Testing

@testable import Qiqiao

private func quickFolderRoot() throws -> URL {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  return root
}

@Test func quickFolderWritesInsideSelectedDirectory() async throws {
  let root = try quickFolderRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let selected = root.appending(path: "七巧 截图")
  try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: false)
  let bookmark = try QuickFolder.bookmark(selected)
  let payload = Data([1, 2, 3])
  let file = try await QuickFolder.save(payload, bookmark: bookmark, stem: "截图", suffix: "png")
  #expect(
    file.deletingLastPathComponent().resolvingSymlinksInPath().path
      == selected.resolvingSymlinksInPath().path)
  #expect(try Data(contentsOf: file) == payload)
}

@Test func quickFolderRejectsFilesAndInvalidBookmarks() async throws {
  let root = try quickFolderRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appending(path: "file")
  try Data([4]).write(to: file)
  #expect(throws: (any Error).self) { try QuickFolder.bookmark(file) }
  let remote = try #require(URL(string: "https://example.invalid/"))
  #expect(throws: (any Error).self) { try QuickFolder.bookmark(remote) }
  for bookmark in [Data(), Data("broken".utf8), try file.bookmarkData()] {
    await #expect(throws: (any Error).self) {
      try await QuickFolder.save(Data([3]), bookmark: bookmark, stem: "截图", suffix: "png")
    }
  }
  #expect(try Data(contentsOf: file) == Data([4]))
  #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["file"])
}

@Test func quickFolderRequiresReselectionAfterMove() async throws {
  let root = try quickFolderRoot()
  let manager = FileManager.default
  defer { try? manager.removeItem(at: root) }
  let original = root.appending(path: "original")
  let moved = root.appending(path: "moved")
  try manager.createDirectory(at: original, withIntermediateDirectories: false)
  let bookmark = try QuickFolder.bookmark(original)
  try manager.moveItem(at: original, to: moved)
  try manager.createDirectory(at: original, withIntermediateDirectories: false)
  await #expect(throws: (any Error).self) {
    try await QuickFolder.save(Data([5]), bookmark: bookmark, stem: "截图", suffix: "png")
  }
  #expect(try manager.contentsOfDirectory(atPath: original.path).isEmpty)
  #expect(try manager.contentsOfDirectory(atPath: moved.path).isEmpty)
}
