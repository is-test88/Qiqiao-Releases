import Foundation
import Testing

@testable import Qiqiao

private func withPromiseRoot(_ body: (URL, ShelfPromiseDirectory.Pool) throws -> Void) throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try fm.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: root) }
  try body(root, ShelfPromiseDirectory.Pool(in: root))
}

@Test func shelfPromiseDirectoryKeepsOnlyItsOwnLiveBatch() throws {
  try withPromiseRoot { base, pool in
    let fm = FileManager.default
    let other = ShelfPromiseDirectory.Pool(in: base)
    let first = try ShelfPromiseDirectory(pool: pool)
    let second = try ShelfPromiseDirectory(pool: other)
    #expect(first.url != second.url)
    #expect(try fm.attributesOfItem(atPath: first.url.path)[.posixPermissions] as? Int == 0o700)
    let a = first.url.appendingPathComponent("测试文件 📷.jpg")
    let b = first.url.appendingPathComponent("e\u{301}cole.txt")
    let c = second.url.appendingPathComponent("测试文件 📷.jpg")
    for file in [a, b, c] { try Data([1, 2, 3]).write(to: file) }
    #expect(try first.check(a) == 3)
    #expect(try first.check(a) == 3)
    #expect(try first.check(b) == 3)
    #expect(try second.check(c) == 3)
    #expect(throws: (any Error).self) { try first.check(c) }
    first.discard(a)
    first.discard(c)
    other.cleanExpired()
    #expect(!fm.fileExists(atPath: a.path))
    #expect(fm.fileExists(atPath: b.path))
    pool.cleanSession()
    #expect(!fm.fileExists(atPath: first.url.path))
    #expect(try second.check(c) == 3)
    withExtendedLifetime((first, second)) {}
  }
}

@Test func shelfPromiseDirectoryRequiresDirectRegularFiles() throws {
  try withPromiseRoot { base, pool in
    let fm = FileManager.default
    var held: ShelfPromiseDirectory? = try ShelfPromiseDirectory(pool: pool)
    let root = try #require(held?.url)
    let outside = base.appendingPathComponent("outside")
    let folder = root.appendingPathComponent("nested")
    let nested = folder.appendingPathComponent("inner")
    let link = root.appendingPathComponent("soft")
    let hard = root.appendingPathComponent("hard")
    let pipe = root.appendingPathComponent("pipe")
    try Data([9]).write(to: outside)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    try Data([1]).write(to: nested)
    try fm.createSymbolicLink(at: link, withDestinationURL: outside)
    try fm.linkItem(at: outside, to: hard)
    #expect(mkfifo(pipe.path, 0o600) == 0)
    for file in [folder, nested, outside, link, hard, pipe] {
      #expect(throws: (any Error).self) { try held?.check(file) }
      held?.discard(file)
    }
    held = nil
    pool.cleanExpired()
    #expect(try Data(contentsOf: outside) == Data([9]))
    #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == outside.path)
    #expect(try Data(contentsOf: nested) == Data([1]))
    #expect(fm.fileExists(atPath: hard.path))
  }
}

@Test func shelfPromiseDirectoryChecksLimitAndRemovesOversizedInput() throws {
  try withPromiseRoot { _, pool in
    let group = try ShelfPromiseDirectory(pool: pool)
    let file = group.url.appendingPathComponent("sparse")
    try Data().write(to: file)
    let limit: UInt64 = 512 * 1024 * 1024
    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: limit)
    #expect(try group.check(file) == Int64(limit))
    try handle.truncate(atOffset: limit + 1)
    try handle.close()
    #expect(throws: POSIXError(.EFBIG)) { try group.check(file) }
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }
}

@Test func shelfPromiseDirectoryNeverDeletesAReplacement() throws {
  try withPromiseRoot { base, pool in
    let fm = FileManager.default
    var held: ShelfPromiseDirectory? = try ShelfPromiseDirectory(pool: pool)
    let file = try #require(held?.url.appendingPathComponent("sample"))
    try Data([1]).write(to: file)
    #expect(try held?.check(file) == 1)
    try fm.moveItem(at: file, to: base.appendingPathComponent("original"))
    try Data([2]).write(to: file)
    #expect(throws: (any Error).self) { try held?.check(file) }
    held?.discard(file)
    held = nil
    pool.cleanExpired()
    #expect(try Data(contentsOf: file) == Data([2]))
  }
}

@Test func shelfPromiseDirectoryRecoversExpiredBatchOnly() throws {
  try withPromiseRoot { base, pool in
    let fm = FileManager.default
    var held: ShelfPromiseDirectory? = try ShelfPromiseDirectory(pool: pool)
    let root = try #require(held?.url)
    let file = root.appendingPathComponent("saved")
    try Data([1]).write(to: file)
    #expect(try held?.check(file) == 1)
    let away = base.appendingPathComponent("away")
    try fm.moveItem(at: root, to: away)
    try fm.createSymbolicLink(at: root, withDestinationURL: away)
    #expect(throws: (any Error).self) { try held?.check(file) }
    held = nil
    pool.cleanExpired()
    #expect(try fm.destinationOfSymbolicLink(atPath: root.path) == away.path)
    #expect(try Data(contentsOf: file) == Data([1]))
    try fm.removeItem(at: root)
    try fm.moveItem(at: away, to: root)
    pool.cleanExpired()
    #expect(!fm.fileExists(atPath: root.path))
  }
}

@Test func shelfPromiseDirectoryDetectsTemporaryPathsLexically() throws {
  try withPromiseRoot { _, pool in
    let holder = try ShelfPromiseDirectory(pool: pool)
    let root = holder.url.deletingLastPathComponent()
    #expect(pool.contains(root))
    #expect(pool.contains(URL(fileURLWithPath: root.path.lowercased(), isDirectory: true)))
    #expect(pool.contains(holder.url.appendingPathComponent("a")))
    let alias =
      root.path.hasPrefix("/private/") ? String(root.path.dropFirst(8)) : "/private" + root.path
    #expect(pool.contains(URL(fileURLWithPath: alias, isDirectory: true)))
    #expect(!pool.contains(URL(fileURLWithPath: root.path + "-other", isDirectory: true)))
    #expect(!pool.contains(URL(string: "file://remote.invalid/var/temp")!))
    #expect(!pool.contains(URL(string: "https://example.org")!))
  }
}
