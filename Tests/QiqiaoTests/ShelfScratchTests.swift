import Foundation
import Testing

@testable import Qiqiao

private func withScratchPool(_ body: (URL, ShelfScratch.Pool) throws -> Void) throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try fm.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: root) }
  try body(root, ShelfScratch.Pool(in: root))
}

@Test func shelfScratchKeepsLiveCopiesAndRemovesEmptyGroup() throws {
  try withScratchPool { base, pool in
    let fm = FileManager.default
    let input = ShelfContent.text("测试样本 🟧")
    var a: ShelfScratch? = try ShelfScratch(input, pool: pool)
    var b: ShelfScratch? = try ShelfScratch(input, pool: pool)
    let first = try #require(a?.url)
    let second = try #require(b?.url)
    let group = first.deletingLastPathComponent()
    #expect(first != second && second.deletingLastPathComponent() == group)
    #expect(try fm.attributesOfItem(atPath: first.path)[.posixPermissions] as? Int == 0o400)
    #expect(try fm.attributesOfItem(atPath: group.path)[.posixPermissions] as? Int == 0o700)
    #expect(try input.encodedFile().count == a?.byteCount)
    ShelfScratch.Pool(in: base).cleanExpired()
    #expect(try Data(contentsOf: first) == input.encodedFile())
    a = nil
    #expect(!fm.fileExists(atPath: first.path))
    #expect(try Data(contentsOf: second) == input.encodedFile())
    b = nil
    #expect(!fm.fileExists(atPath: group.path))
  }
}

@Test func shelfScratchCleansOrphanWithoutTouchingOtherFiles() throws {
  try withScratchPool { base, pool in
    let fm = FileManager.default
    var scratch: ShelfScratch? = try ShelfScratch(
      .link(URL(string: "https://example.org")!), pool: pool)
    let file = try #require(scratch?.url)
    let other = file.deletingLastPathComponent().appendingPathComponent("other")
    try Data([1]).write(to: other)
    // Hold a renamed copy past deinit to simulate a process that exited without unlinking.
    let held = base.appendingPathComponent("held")
    try fm.moveItem(at: file, to: held)
    scratch = nil
    try fm.moveItem(at: held, to: file)
    pool.cleanExpired()
    #expect(!fm.fileExists(atPath: file.path))
    #expect(try Data(contentsOf: other) == Data([1]))
  }
}

@Test func shelfScratchRefusesSubstitutedFilesAndSymlinks() throws {
  try withScratchPool { base, pool in
    let fm = FileManager.default
    var first: ShelfScratch? = try ShelfScratch(.text("样本"), pool: pool)
    var second: ShelfScratch? = try ShelfScratch(.text("样本"), pool: pool)
    let link = try #require(first?.url)
    let replacement = try #require(second?.url)
    try fm.removeItem(at: link)
    try fm.removeItem(at: replacement)
    try Data([2]).write(to: replacement)
    try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: replacement.path)
    try fm.createSymbolicLink(at: link, withDestinationURL: replacement)
    first = nil
    second = nil
    pool.cleanExpired()
    #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == replacement.path)
    #expect(try Data(contentsOf: replacement) == Data([2]))
    let root = link.deletingLastPathComponent().deletingLastPathComponent()
    let moved = base.appendingPathComponent("moved")
    try fm.moveItem(at: root, to: moved)
    try fm.createSymbolicLink(at: root, withDestinationURL: moved)
    #expect(throws: (any Error).self) { try ShelfScratch(.text("样本"), pool: pool) }
    pool.cleanExpired()
    #expect(try Data(contentsOf: replacement) == Data([2]))
  }
}

@Test func shelfScratchSessionCleanupDoesNotCrossLiveGroups() throws {
  try withScratchPool { base, pool in
    let peer = ShelfScratch.Pool(in: base)
    let a = try ShelfScratch(.text("one"), pool: pool)
    let b = try ShelfScratch(.text("two"), pool: peer)
    let alias = base.appendingPathComponent("alias")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: a.url)
    #expect(pool.contains(a.url) && pool.contains(b.url) && pool.contains(alias))
    #expect(!pool.contains(base.appendingPathComponent("Qiqiao-Shelf-v1-copy/example")))
    #expect(!pool.contains(URL(string: "https://example.org")!))
    pool.cleanSession()
    #expect(!FileManager.default.fileExists(atPath: a.url.path))
    #expect(try Data(contentsOf: b.url) == Data("two".utf8))
    let c = try ShelfScratch(.text("three"), pool: pool)
    pool.cleanSession()
    #expect(!FileManager.default.fileExists(atPath: c.url.path))
    withExtendedLifetime((a, b, c)) {}
  }
}

@Test func shelfScratchRefusesRenamedActiveGroup() throws {
  try withScratchPool { base, pool in
    let fm = FileManager.default
    var held: ShelfScratch? = try ShelfScratch(.text("sample"), pool: pool)
    let group = try #require(held?.url.deletingLastPathComponent())
    let moved = base.appendingPathComponent("original")
    try fm.moveItem(at: group, to: moved)
    let sibling = base.appendingPathComponent("sibling")
    try fm.createDirectory(at: sibling, withIntermediateDirectories: false)
    try fm.createSymbolicLink(at: group, withDestinationURL: sibling)
    #expect(throws: (any Error).self) { try ShelfScratch(.text("new"), pool: pool) }
    held = nil
    pool.cleanExpired()
    #expect(try fm.destinationOfSymbolicLink(atPath: group.path) == sibling.path)
    #expect(try fm.contentsOfDirectory(atPath: sibling.path).isEmpty)
  }
}
