import Darwin
import Foundation
import Testing

@testable import Qiqiao

private func withRelocationFile(_ body: (URL, URL) throws -> Void) throws {
  let fm = FileManager.default
  let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try fm.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: directory) }
  let folder = directory.appendingPathComponent("收件", isDirectory: true)
  try fm.createDirectory(at: folder, withIntermediateDirectories: false)
  let source = directory.appendingPathComponent("原件.txt")
  try Data([1, 2]).write(to: source)
  try body(source, folder.appendingPathComponent("新 名🪁.txt"))
}

@Test func relocationPreservesIdentityAcrossMoveAndRename() throws {
  try withRelocationFile { source, destination in
    var before = stat(), after = stat()
    try #require(lstat(source.path, &before) == 0)
    let plan = try ShelfRelocation(source)
    try plan.move(to: destination)
    #expect(!FileManager.default.fileExists(atPath: source.path))
    try #require(lstat(destination.path, &after) == 0)
    #expect(before.st_ino == after.st_ino && before.st_dev == after.st_dev)
    let renamed = destination.deletingLastPathComponent().appendingPathComponent("改名.txt")
    try ShelfRelocation(destination).move(to: renamed)
    #expect(try Data(contentsOf: renamed) == Data([1, 2]))
  }
}

@Test func relocationNeverOverwritesExistingItems() throws {
  try withRelocationFile { source, destination in
    let plan = try ShelfRelocation(source)
    try Data([3]).write(to: destination)
    for occupied in [source, destination] {
      #expect(throws: ShelfRelocation.Failure.occupied) { try plan.move(to: occupied) }
    }
    #expect(try Data(contentsOf: destination) == Data([3]))
    try FileManager.default.removeItem(at: destination)
    try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: source)
    #expect(throws: ShelfRelocation.Failure.occupied) { try plan.move(to: destination) }
    #expect(try Data(contentsOf: source) == Data([1, 2]))
  }
}

@Test func relocationRejectsReplacedSourceAndInPlaceEdits() throws {
  try withRelocationFile { source, destination in
    let plan = try ShelfRelocation(source)
    try Data([1, 2]).write(to: source, options: .atomic)
    #expect(throws: ShelfRelocation.Failure.changed) { try plan.move(to: destination) }
    let second = try ShelfRelocation(source)
    try Data([3]).write(to: source)
    #expect(throws: ShelfRelocation.Failure.changed) { try second.move(to: destination) }
    #expect(!FileManager.default.fileExists(atPath: destination.path))
    #expect(try Data(contentsOf: source) == Data([3]))
  }
}

@Test func relocationRejectsLinksDirectoriesAndTraversal() throws {
  try withRelocationFile { source, destination in
    let fm = FileManager.default
    let parent = source.deletingLastPathComponent()
    let folder = destination.deletingLastPathComponent()
    let link = parent.appendingPathComponent("link")
    try fm.createSymbolicLink(at: link, withDestinationURL: source)
    #expect(throws: ShelfRelocation.Failure.unsupported) { _ = try ShelfRelocation(link) }
    let plan = try ShelfRelocation(source)
    let shortcut = parent.appendingPathComponent("shortcut", isDirectory: true)
    try fm.createSymbolicLink(at: shortcut, withDestinationURL: folder)
    let encoded = try #require(URL(string: folder.absoluteString + "a%2Fb"))
    for bad in [folder, encoded, folder.appendingPathComponent("  "),
      folder.appendingPathComponent("../wrong"), shortcut.appendingPathComponent("new")]
    {
      #expect(throws: ShelfRelocation.Failure.self) { try plan.move(to: bad) }
    }
    let hard = parent.appendingPathComponent("hard")
    try fm.linkItem(at: source, to: hard)
    #expect(throws: ShelfRelocation.Failure.unsupported) { _ = try ShelfRelocation(source) }
    #expect(throws: ShelfRelocation.Failure.changed) { try plan.move(to: destination) }
    #expect(try Data(contentsOf: source) == Data([1, 2]))
  }
}

@Test func relocationReportsCommittedIfDestinationChangesAfterRename() throws {
  try withRelocationFile { source, destination in
    let plan = try ShelfRelocation(source)
    let moved = destination.appendingPathExtension("moved")
    #expect(throws: ShelfRelocation.Failure.committed) {
      try plan.move(to: destination) {
        try? FileManager.default.moveItem(at: destination, to: moved)
        try? Data([3]).write(to: destination, options: .withoutOverwriting)
      }
    }
    #expect(try Data(contentsOf: moved) == Data([1, 2]))
    #expect(try Data(contentsOf: destination) == Data([3]))
    #expect(!FileManager.default.fileExists(atPath: source.path))
  }
}

@Test func relocationRejectsReplacedSourceDirectoryAndSymlinkedAncestors() throws {
  try withRelocationFile { source, destination in
    let fm = FileManager.default
    let parent = destination.deletingLastPathComponent()
    let old = parent.deletingLastPathComponent().appendingPathComponent("旧目录", isDirectory: true)
    try fm.moveItem(at: source, to: destination)
    let plan = try ShelfRelocation(destination)
    try fm.moveItem(at: parent, to: old)
    try fm.createSymbolicLink(at: parent, withDestinationURL: old)
    #expect(throws: ShelfRelocation.Failure.self) { try plan.move(to: source) }
    try fm.removeItem(at: parent)
    try fm.createDirectory(at: parent, withIntermediateDirectories: false)
    try Data([4]).write(to: destination)
    #expect(throws: ShelfRelocation.Failure.changed) { try plan.move(to: source) }
    #expect(try Data(contentsOf: destination) == Data([4]))
    #expect(try Data(contentsOf: old.appendingPathComponent(destination.lastPathComponent)) == Data([1, 2]))
    #expect(!fm.fileExists(atPath: source.path))
  }
}
