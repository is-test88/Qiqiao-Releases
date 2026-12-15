import Darwin
import Foundation
import Testing

@testable import Qiqiao

private func barFixture(_ run: (URL) throws -> Void) throws {
  let manager = FileManager.default
  let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try manager.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? manager.removeItem(at: root) }
  try run(root)
}

private let syntheticRules = BarRules(["arrOfAlwaysDisplay": ["演示 >>> example.demo"]])

@Test func libraryBatchesCommitOnlyOnCompleteSuccess() throws {
  try barFixture { folder in
    var library = BarLibrary()
    let first = folder.appendingPathComponent("方案一.plist")
    let second = folder.appendingPathComponent("方案二.plist")
    let broken = folder.appendingPathComponent("损坏.plist")
    let other = BarRules(["arrOfForEverHidden": ["保密 >>> example.hidden"]])
    try BarLibrary.save(syntheticRules, to: first)
    try BarLibrary.save(other, to: second)
    try Data("not a plist".utf8).write(to: broken)
    #expect(throws: (any Error).self) { try BarLibrary.save(other, to: first) }
    #expect(throws: (any Error).self) { try library.load([first, broken]) }
    #expect(!library.canUndo && library.layouts.profiles.isEmpty)
    try library.load([first, second])
    let prior = library.layouts
    #expect(prior.profiles.map(\.rules) == [syntheticRules, other])
    #expect(prior.selected?.name == "方案二")
    #expect(throws: (any Error).self) { try library.load([second, broken]) }
    #expect(throws: (any Error).self) {
      try library.change { next in
        next.clear()
        throw CocoaError(.fileWriteUnknown)
      }
    }
    #expect(library.layouts.profiles == prior.profiles)
    #expect(library.layouts.selected == prior.selected)
    library.undo()
    #expect(!library.canUndo && library.layouts.profiles.isEmpty)
  }
}

@Test func libraryRefusesLinksSpecialFilesAndOversize() throws {
  try barFixture { folder in
    let manager = FileManager.default
    let file = folder.appendingPathComponent("数据.plist")
    let link = folder.appendingPathComponent("链接.plist")
    let missing = folder.appendingPathComponent("未创建.plist")
    let fifo = folder.appendingPathComponent("管道.plist")
    let large = folder.appendingPathComponent("过大.plist")
    let hard = folder.appendingPathComponent("硬链接.plist")
    try manager.createSymbolicLink(at: link, withDestinationURL: missing)
    #expect(throws: (any Error).self) { try BarLibrary.save(syntheticRules, to: link) }
    #expect(!manager.fileExists(atPath: missing.path))
    try BarLibrary.save(syntheticRules, to: missing)
    try BarLibrary.save(syntheticRules, to: file)
    try manager.linkItem(at: file, to: hard)
    try Data(count: BarRules.maxBytes + 1).write(to: large)
    guard mkfifo(fifo.path, 0o600) == 0 else { throw POSIXError(.EIO) }
    var library = BarLibrary()
    for unsupported in [folder, link, hard, fifo, large] {
      #expect(throws: (any Error).self) { try library.load([unsupported]) }
      #expect(throws: (any Error).self) { try BarLibrary.save(syntheticRules, to: unsupported) }
    }
    #expect(!library.canUndo && library.layouts.profiles.isEmpty)
  }
}

@Test func libraryHasBoundedUndoAndLayoutCapacity() throws {
  var library = BarLibrary()
  for n in 1...12 {
    library.change { $0.add(name: String(n), rules: syntheticRules) }
  }
  library.change { _ in }
  for _ in 0..<11 { library.undo() }
  #expect(library.layouts.profiles.count == 2)
  #expect(library.layouts.selected?.name == "2")
  #expect(!library.canUndo)
  try barFixture { folder in
    let file = folder.appendingPathComponent("测试.plist")
    try BarLibrary.save(syntheticRules, to: file)
    #expect(throws: (any Error).self) { try library.load([]) }
    #expect(throws: (any Error).self) { try library.load(Array(repeating: file, count: 9)) }
    for count in [8, 8, 8, 6] { try library.load(Array(repeating: file, count: count)) }
    #expect(library.layouts.profiles.count == 32)
    #expect(throws: (any Error).self) { try library.load([file]) }
    library.change { $0.add(name: "溢出", rules: syntheticRules) }
    #expect(library.layouts.profiles.count == 32)
    library.undo()
    #expect(library.layouts.profiles.count == 26)
  }
}

@Test func libraryCommitRejectsStaleMenuAfterUndoAndKeepsHistory() {
  var library = BarLibrary()
  let empty = BarRules()
  let initial = library.revision
  let created = library.commit(syntheticRules, replacing: empty, revision: initial)
  #expect(created)
  let revision = library.revision
  let mismatch = library.commit(empty, replacing: empty, revision: revision)
  #expect(!mismatch)
  let unchanged = library.commit(syntheticRules, replacing: syntheticRules, revision: revision)
  #expect(!unchanged)
  #expect(library.revision == revision)
  library.undo()
  #expect(!library.canUndo && library.layouts.selected == nil)
  let stale = library.commit(syntheticRules, replacing: empty, revision: initial)
  #expect(!stale)
  #expect(!library.canUndo)
  let fresh = library.revision
  let retried = library.commit(syntheticRules, replacing: empty, revision: fresh)
  #expect(retried)
  #expect(library.layouts.profiles.count == 1)
}
