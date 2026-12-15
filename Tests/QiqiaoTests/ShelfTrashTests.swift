import Foundation
import Testing

@testable import Qiqiao

private func withTrashFixture(_ body: (URL, URL) throws -> Void) throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try fm.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: root) }
  let folder = root.appendingPathComponent("原位置", isDirectory: true)
  let fake = root.appendingPathComponent(".Trashes", isDirectory: true)
  for directory in [folder, fake] {
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
  }
  let source = folder.appendingPathComponent("原稿.txt")
  try Data([1, 2]).write(to: source)
  try body(source, fake.appendingPathComponent("原稿 2.txt"))
}

private func simulateTrash(_ source: URL, _ destination: URL) throws -> ShelfTrash.Receipt {
  try ShelfTrash(source).perform { file in
    try FileManager.default.moveItem(at: file, to: destination)
    return destination
  }
}

@Test func trashUsesReturnedNameAndDoesNotOverwriteOnRestore() throws {
  try withTrashFixture { source, destination in
    let receipt = try simulateTrash(source, destination)
    #expect(receipt.source == source)
    #expect(receipt.trashed == destination)
    #expect(throws: ShelfTrash.Failure.alreadyTrashed) { _ = try ShelfTrash(destination) }
    try Data([3]).write(to: source, options: .withoutOverwriting)
    #expect(!receipt.matchesRestored(source))
    #expect(throws: ShelfRelocation.Failure.occupied) { try receipt.restore() }
    #expect(try Data(contentsOf: source) == Data([3]))
    try FileManager.default.removeItem(at: source)
    try receipt.restore()
    #expect(receipt.matchesRestored(source))
    #expect(try Data(contentsOf: source) == Data([1, 2]))
    #expect(!FileManager.default.fileExists(atPath: destination.path))
    #expect(throws: ShelfRelocation.Failure.self) { try receipt.restore() }
  }
}

@Test func trashRejectsChangedOriginalBeforeInvokingMover() throws {
  try withTrashFixture { source, _ in
    let plan = try ShelfTrash(source)
    try Data([3, 4]).write(to: source, options: .atomic)
    #expect(throws: ShelfRelocation.Failure.changed) {
      _ = try plan.perform { _ in
        Issue.record("原件已替换，不应移入废纸篓")
        throw CocoaError(.fileWriteUnknown)
      }
    }
    #expect(try Data(contentsOf: source) == Data([3, 4]))
  }
}

@Test func trashRejectsLinksAndAliasFiles() throws {
  try withTrashFixture { source, _ in
    let link = source.appendingPathExtension("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
    #expect(throws: ShelfRelocation.Failure.unsupported) { _ = try ShelfTrash(link) }
    let alias = source.appendingPathExtension("alias")
    let data = try source.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
    try URL.writeBookmarkData(data, to: alias)
    #expect(throws: ShelfRelocation.Failure.unsupported) {
      _ = try ShelfTrash(alias).perform { _ in
        Issue.record("不能移动替身")
        throw CocoaError(.fileWriteUnknown)
      }
    }
    #expect(try Data(contentsOf: source) == Data([1, 2]))
  }
}

@Test func trashCannotRestoreToReplacedParent() throws {
  try withTrashFixture { source, destination in
    let receipt = try simulateTrash(source, destination)
    let parent = source.deletingLastPathComponent()
    let old = parent.deletingLastPathComponent().appendingPathComponent("旧目录")
    try FileManager.default.moveItem(at: parent, to: old)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
    #expect(throws: ShelfRelocation.Failure.changed) { try receipt.restore() }
    #expect(try Data(contentsOf: destination) == Data([1, 2]))
    #expect(!FileManager.default.fileExists(atPath: source.path))
  }
}

@Test func trashRejectsReplacementAtReturnedLocation() throws {
  try withTrashFixture { source, destination in
    let receipt = try simulateTrash(source, destination)
    try Data([9]).write(to: destination, options: .atomic)
    #expect(throws: ShelfRelocation.Failure.changed) { try receipt.restore() }
    #expect(try Data(contentsOf: destination) == Data([9]))
    #expect(!FileManager.default.fileExists(atPath: source.path))
  }
}

@Test func trashInvalidResultAfterMoveIsCommittedAndNeverRetried() throws {
  try withTrashFixture { source, destination in
    let unrelated = destination.appendingPathExtension("other")
    try Data([9]).write(to: unrelated)
    let plan = try ShelfTrash(source)
    #expect(throws: ShelfTrash.Failure.committed) {
      _ = try plan.perform { file in
        try FileManager.default.moveItem(at: file, to: destination)
        return unrelated
      }
    }
    #expect(try Data(contentsOf: unrelated) == Data([9]))
    #expect(try Data(contentsOf: destination) == Data([1, 2]))
    #expect(!FileManager.default.fileExists(atPath: source.path))
  }
}

@Test func trashRejectedBySystemPreservesSource() throws {
  try withTrashFixture { source, _ in
    let plan = try ShelfTrash(source)
    #expect(throws: CocoaError.self) {
      _ = try plan.perform { _ in throw CocoaError(.fileWriteNoPermission) }
    }
    #expect(try Data(contentsOf: source) == Data([1, 2]))
  }
}
