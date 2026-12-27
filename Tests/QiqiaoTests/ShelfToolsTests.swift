import Foundation
import Testing

@testable import Qiqiao

@Test func sameNamedShelfFilesShowOnlyTheFoldersNeededToTellThemApart() throws {
  let files = ["品牌/交付/设计稿.pdf", "产品/交付/设计稿.pdf", "归档/设计稿.pdf", "附件/图.png"]
    .map { URL(fileURLWithPath: "/tmp/示例/" + $0, isDirectory: false) }
  var shelf = Shelf(urls: files, missing: [files[1]])
  #expect(shelf.fileOrigins() == [files[0]: "品牌/交付", files[1]: "产品/交付", files[2]: "归档"])
  #expect(shelf.chosen([]) == [files[0], files[2], files[3]])
  shelf.urls.remove(at: 1)
  #expect(shelf.fileOrigins() == [files[0]: "交付", files[2]: "归档"])
  shelf.urls.removeFirst()
  #expect(shelf.fileOrigins().isEmpty)

  let copy = try ShelfAccess.materialize(.text("仅测试数据"))
  let original = URL(fileURLWithPath: "/tmp/文件/" + copy.url.lastPathComponent, isDirectory: false)
  let mixed = Shelf(urls: [copy.url, original], accesses: [copy.url: copy.access])
  #expect(mixed.fileOrigins().isEmpty)
}

@Test func shelfSelectionAndCopy() async throws {
  let fm = FileManager.default
  let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let destination = base.appendingPathComponent("out")
  try fm.createDirectory(at: destination, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: base) }
  let files = ["图.txt", "a b.txt"].map { base.appendingPathComponent($0) }
  for url in files { try Data(url.lastPathComponent.utf8).write(to: url) }
  let shelf = Shelf(urls: files, missing: [files[0]])
  #expect(shelf.chosen([]) == [files[1]])
  #expect(shelf.chosen([files[0]]).isEmpty)
  let results = try await ShelfFiles.copy(files, to: destination)
  #expect(try String(contentsOf: results[0], encoding: .utf8) == "图.txt")
  #expect(throws: CocoaError.self) { try ShelfFiles.targets(files, in: destination) }
  #expect(throws: CocoaError.self) { try ShelfFiles.targets([base], in: destination) }
  let archive = base.appendingPathComponent("result.zip")
  try await ShelfFiles.archive(files, to: archive)
  #expect(try Data(contentsOf: archive).prefix(2) == Data([80, 75]))
  #expect(files.allSatisfy { fm.fileExists(atPath: $0.path) })
}

@Test func archiveFlagsAndMalformedInput() async throws {
  let fm = FileManager.default
  let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try fm.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: folder) }
  let file = folder.appendingPathComponent("图🍊.txt")
  try Data("PK\u{3}\u{4}中文".utf8).write(to: file)
  let zip = folder.appendingPathComponent("out.zip")
  try await ShelfFiles.archive([file], to: zip)
  let bytes = try Data(contentsOf: zip)
  try ArchiveNames.inspect(bytes) { _, _ in Issue.record("missing UTF-8 flag") }
  try ArchiveNames.normalize(zip)
  #expect(try Data(contentsOf: zip) == bytes)
  for bad in [
    Data(), Data(bytes.dropLast()), Data(bytes.prefix(20)), Data(repeating: 255, count: 96),
  ] {
    #expect(throws: CocoaError.self) { try ArchiveNames.inspect(bad) { _, _ in } }
  }
}

@Test(arguments: ["source", "directory", "collision", "write"])
func shelfCopyStopsAfterFirstCompletedItem(change: String) async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  let folder = root.appendingPathComponent("out", isDirectory: true)
  let preserved = root.appendingPathComponent("original", isDirectory: true)
  try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }
  let files = ["first", "second", "third"].map { root.appendingPathComponent($0) }
  for file in files { try Data([1]).write(to: file) }
  let second = folder.appendingPathComponent("second")
  do {
    _ = try await ShelfFiles.copy(files, to: ShelfImageDestination(folder), progress: { completed in
      guard completed == 1 else { return }
      let fm = FileManager.default
      switch change {
      case "source": try Data([9]).write(to: files[1], options: .atomic)
      case "directory":
        try fm.moveItem(at: folder, to: preserved)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
      case "collision": try Data([8]).write(to: second)
      default: break
      }
    }, write: { source, output in
      if change == "write", source == files[1] { throw CocoaError(.fileWriteOutOfSpace) }
      try FileManager.default.copyItem(at: source, to: output)
    })
    Issue.record("中途变更后仍报告全部完成")
  } catch let error as ShelfFiles.Interrupted {
    #expect(error.completed == 1 && error.total == 3)
    #expect(error.message.contains("1/3"))
  }
  let original = change == "directory" ? preserved : folder
  #expect(try Data(contentsOf: original.appendingPathComponent("first")) == Data([1]))
  #expect(!fm.fileExists(atPath: folder.appendingPathComponent("third").path))
  if change == "collision" {
    #expect(try Data(contentsOf: second) == Data([8]))
  } else {
    #expect(!fm.fileExists(atPath: second.path))
  }
  #expect(try Data(contentsOf: files[1]) == Data([change == "source" ? 9 : 1]))
}
