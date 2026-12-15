import Darwin
import Foundation
import Testing

@testable import Qiqiao

private func archiveTestFolder() throws -> URL {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  return root
}

@Test func clipArchiveFilePublishesVerifiedBytesAndPreservesOldPackage() throws {
  let root = try archiveTestFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let url = root.appendingPathComponent("测试 归档.qqclip")
  var data = Data(repeating: 0x3c, count: 1024 * 1024 + 8)
  data.append(contentsOf: [0, 1, 2, 3])
  let bytes = data.dropFirst(5)
  try ClipArchiveFile.write(bytes, to: url)
  #expect(try Data(contentsOf: url) == bytes)
  #expect(try ClipArchiveFile.read(url) == bytes)
  var original = stat()
  try #require(lstat(url.path, &original) == 0)
  #expect(original.st_mode & 0o077 == 0)
  do {
    try ClipArchiveFile.write(Data([7]), to: url)
    Issue.record("覆盖了已有备份")
  } catch {
    #expect(error.localizedDescription.contains("同名"))
    #expect(!error.localizedDescription.contains(url.lastPathComponent))
  }
  var current = stat()
  try #require(lstat(url.path, &current) == 0)
  #expect(original.st_ino == current.st_ino)
  #expect(try ClipArchiveFile.read(url) == bytes)
  #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [url.lastPathComponent])
}

@Test func clipArchiveFileConcurrentPublishHasExactlyOneWinner() async throws {
  let root = try archiveTestFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let url = root.appendingPathComponent("shared.qqclip")
  let winners = await withTaskGroup(of: UInt8?.self) { group in
    for byte in UInt8(1)...4 {
      group.addTask {
        do {
          try ClipArchiveFile.write(Data(repeating: byte, count: 8193), to: url)
          return byte
        } catch { return nil }
      }
    }
    var result = [UInt8]()
    for await value in group { if let value { result.append(value) } }
    return result
  }
  try #require(winners.count == 1)
  #expect(try ClipArchiveFile.read(url) == Data(repeating: winners[0], count: 8193))
}

@Test func clipArchiveFileRejectsLinksPipesAndDirectoriesWithoutTouchingTargets() throws {
  let fm = FileManager.default
  let root = try archiveTestFolder()
  defer { try? fm.removeItem(at: root) }
  let file = root.appendingPathComponent("old.qqclip")
  let bytes = Data("旧包".utf8)
  try bytes.write(to: file)
  let missing = root.appendingPathComponent("new.qqclip")
  let link = root.appendingPathComponent("link.qqclip")
  let dangling = root.appendingPathComponent("dangling.qqclip")
  let directory = root.appendingPathComponent("dir.qqclip", isDirectory: false)
  let pipe = root.appendingPathComponent("pipe.qqclip")
  let indirect = root.appendingPathComponent("indirect")
  try fm.createDirectory(at: directory, withIntermediateDirectories: false)
  try fm.createSymbolicLink(at: link, withDestinationURL: file)
  try fm.createSymbolicLink(at: dangling, withDestinationURL: missing)
  try fm.createSymbolicLink(at: indirect, withDestinationURL: root)
  try #require(mkfifo(pipe.path, 0o600) == 0)
  for url in [directory, pipe, link, dangling, indirect.appendingPathComponent(file.lastPathComponent),
              indirect.appendingPathComponent(missing.lastPathComponent)] {
    #expect(throws: (any Error).self) { try ClipArchiveFile.read(url) }
    #expect(throws: (any Error).self) { try ClipArchiveFile.write(bytes, to: url) }
  }
  #expect(!fm.fileExists(atPath: missing.path))
  #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == file.path)
  #expect(try ClipArchiveFile.read(file) == bytes)
  let hard = root.appendingPathComponent("hard.qqclip")
  try fm.linkItem(at: file, to: hard)
  #expect(throws: (any Error).self) { try ClipArchiveFile.read(hard) }
  #expect(throws: (any Error).self) { try ClipArchiveFile.read(file) }
  #expect(try Data(contentsOf: file) == bytes)
}

@Test func clipArchiveFileBoundsBothDirectionsAndRejectsAmbiguousURLs() throws {
  let root = try archiveTestFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let url = root.appendingPathComponent("empty.qqclip")
  #expect(throws: (any Error).self) { try ClipArchiveFile.write(Data(), to: url) }
  #expect(throws: (any Error).self) {
    try ClipArchiveFile.write(Data(count: ClipArchiveCipher.byteLimit + 1), to: url)
  }
  for address in ["https://example.invalid/archive.qqclip", "file://example.invalid/test.qqclip",
                  url.absoluteString + "?arg", url.absoluteString + "#fragment",
                  url.absoluteString + "%00", url.absoluteString + "%2Fname"] {
    let invalid = try #require(URL(string: address))
    #expect(throws: (any Error).self) { try ClipArchiveFile.read(invalid) }
    #expect(throws: (any Error).self) { try ClipArchiveFile.write(Data([1]), to: invalid) }
  }
  #expect(!FileManager.default.fileExists(atPath: url.path))
  try Data().write(to: url)
  #expect(throws: (any Error).self) { try ClipArchiveFile.read(url) }
  try #require(truncate(url.path, off_t(ClipArchiveCipher.byteLimit + 1)) == 0)
  #expect(throws: (any Error).self) { try ClipArchiveFile.read(url) }
}

@Test func clipArchiveFileCancellationNeverPublishes() async throws {
  let root = try archiveTestFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let url = root.appendingPathComponent("cancelled.qqclip")
  let cancelled = await Task.detached {
    withUnsafeCurrentTask { $0?.cancel() }
    do {
      try ClipArchiveFile.write(Data([7]), to: url)
      return false
    } catch is CancellationError { return true }
    catch { return false }
  }.value
  #expect(cancelled)
  #expect(!FileManager.default.fileExists(atPath: url.path))
}
