import Darwin
import Foundation
import Testing

@testable import Qiqiao

struct ShelfTextFileTests {
  private let fm = FileManager.default

  private func temporaryFolder() throws -> URL {
    let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    return folder
  }

  @Test func supportsMissingLocalCandidatesByExtensionWithoutReadingThem() throws {
    let folder = try temporaryFolder()
    defer { try? fm.removeItem(at: folder) }
    for ext in ["TXT", "Md", "Markdown", "CSV", "tSv", "log", "JSON", "rTf"] {
      let file = folder.appendingPathComponent("合成 #1.\(ext)", isDirectory: false)
      #expect(ShelfTextFile.supports(file))
      #expect(throws: (any Error).self) { try ShelfTextFile.read(file) }
      let bytes = Data("示例\r\n".utf8)
      try bytes.write(to: file)
      #expect(try ShelfTextFile.read(file) == bytes)
    }
  }

  @Test func rejectsRemoteMalformedAndUnsupportedURLs() throws {
    for address in [
      "https://example.invalid/report.txt", "file://example.invalid/report.txt",
      "file:///tmp/record%00.txt", "file:///tmp/data%2Ffile.txt", "file:///tmp/file.txt?x",
      "file:///tmp/file.txt#y", "file:///tmp/file.txt/", "file:///tmp/file.txt.zip",
      "file:///tmp/file.rtfD", "file:///tmp/no-extension",
    ] {
      let url = try #require(URL(string: address))
      #expect(!ShelfTextFile.supports(url))
      #expect(throws: (any Error).self) { try ShelfTextFile.read(url) }
    }
  }

  @Test func returnsExactBytesIncludingEmptyAndRejectsOversize() throws {
    let folder = try temporaryFolder()
    defer { try? fm.removeItem(at: folder) }
    let file = folder.appendingPathComponent("内容.txt")
    for size in [0, 1, 1024 * 1024] {
      let bytes = Data(repeating: 0xff, count: size)
      try bytes.write(to: file)
      #expect(try ShelfTextFile.read(file) == bytes)
    }
    try Data(repeating: 0, count: 1024 * 1024 + 1).write(to: file)
    #expect(throws: POSIXError.self) { try ShelfTextFile.read(file) }
  }

  @Test func rejectsSymlinkComponentsDirectoriesAndPipes() throws {
    let folder = try temporaryFolder()
    defer { try? fm.removeItem(at: folder) }
    let file = folder.appendingPathComponent("sample.txt")
    try Data("文本".utf8).write(to: file)
    let link = folder.appendingPathComponent("link.txt")
    let alias = folder.appendingPathComponent("alias", isDirectory: true)
    let directory = folder.appendingPathComponent("folder.txt", isDirectory: false)
    let pipe = folder.appendingPathComponent("pipe.txt")
    try fm.createSymbolicLink(at: link, withDestinationURL: file)
    try fm.createSymbolicLink(at: alias, withDestinationURL: folder)
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    try #require(mkfifo(pipe.path, 0o600) == 0)
    for url in [link, alias.appendingPathComponent("sample.txt"), directory, pipe] {
      #expect(throws: (any Error).self) { try ShelfTextFile.read(url) }
    }
  }

  @Test func rejectsReplacedRemovedResizedAndSameLengthEditedFiles() throws {
    let folder = try temporaryFolder()
    defer { try? fm.removeItem(at: folder) }
    let file = folder.appendingPathComponent("sample.log")
    let original = Data("abc".utf8)
    let changes: [() throws -> Void] = [
      { try original.write(to: file, options: .atomic) },
      { try self.fm.removeItem(at: file) },
      { try Data("abcdef".utf8).write(to: file) },
      {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.write(contentsOf: Data("xyz".utf8))
      },
    ]
    for change in changes {
      try original.write(to: file)
      try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: file.path)
      var changed = false
      #expect(throws: (any Error).self) {
        try ShelfTextFile.read(file) {
          try change()
          changed = true
        }
      }
      #expect(changed)
    }
  }
}
