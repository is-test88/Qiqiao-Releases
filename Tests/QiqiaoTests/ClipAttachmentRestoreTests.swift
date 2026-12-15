import Darwin
import Foundation
import Testing

@testable import Qiqiao

private func restoreTestFolder() throws -> URL {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  return root
}

private func restoreAsset(_ path: String, _ bytes: Data = Data()) -> ClipAttachment {
  let url = URL(fileURLWithPath: path, isDirectory: false)
  return ClipAttachment(reference: Data(url.absoluteString.utf8), bytes: bytes)
}

@Test func clipAttachmentRestorePlansWithoutIOAndPublishesDistinctRegularFiles() throws {
  let fm = FileManager.default
  let root = try restoreTestFolder()
  defer { try? fm.removeItem(at: root) }
  let parent = root.appendingPathComponent("未创建目录", isDirectory: true)
  let bytes = Data(repeating: 37, count: 1024 * 1024 + 15).dropFirst(7)
  let assets = [
    restoreAsset("/old/Report.txt"), restoreAsset("/old/other/Report.txt", bytes),
    restoreAsset("/old/REPORT.TXT", Data([0, 1, 255])),
    restoreAsset("/old/.隐藏\u{202e}\n:名称.pdf", Data([4])),
    restoreAsset("/old/" + String(repeating: "长", count: 120) + ".png", Data([8])),
  ]
  let plan = try ClipAttachmentRestore(assets, parent: parent)
  #expect(!fm.fileExists(atPath: parent.path))
  #expect(plan.destinations.count == assets.count)
  #expect(plan.destinations[assets[0].reference]?.lastPathComponent == "Report.txt")
  #expect(plan.destinations[assets[1].reference]?.lastPathComponent == "Report 2.txt")
  #expect(plan.destinations[assets[2].reference]?.pathExtension == "TXT")
  #expect(plan.destinations[assets[4].reference]?.pathExtension == "png")
  let names = plan.destinations.values.map { $0.lastPathComponent.lowercased() }
  #expect(Set(names).count == assets.count)
  for name in names {
    #expect(!name.hasPrefix(".") && !name.contains(":") && name.utf8.count <= 255)
    #expect(name.rangeOfCharacter(from: .controlCharacters) == nil)
  }
  try fm.createDirectory(at: parent, withIntermediateDirectories: false)
  try plan.publish()
  #expect(try fm.contentsOfDirectory(atPath: parent.path) == [plan.folder.lastPathComponent])
  #expect(try fm.contentsOfDirectory(atPath: plan.folder.path).count == assets.count)
  for asset in assets {
    let url = try #require(plan.destinations[asset.reference])
    #expect(url.deletingLastPathComponent().path == plan.folder.path)
    var info = stat()
    try #require(lstat(url.path, &info) == 0)
    #expect(info.st_mode & S_IFMT == S_IFREG && info.st_mode & 0o7777 == 0o600)
    #expect(try Data(contentsOf: url) == asset.bytes)
  }
}

@Test func clipAttachmentRestoreRefusesCollisionCleansStageAndRetriesSamePlan() throws {
  let fm = FileManager.default
  let root = try restoreTestFolder()
  defer { try? fm.removeItem(at: root) }
  let asset = restoreAsset("/old/文件.txt", Data([8]))
  let plan = try ClipAttachmentRestore([asset], parent: root)
  let target = try #require(plan.destinations[asset.reference])
  try fm.createDirectory(at: plan.folder, withIntermediateDirectories: false)
  try Data([9]).write(to: target)
  #expect(throws: (any Error).self) { try plan.publish() }
  #expect(try Data(contentsOf: target) == Data([9]))
  #expect(try fm.contentsOfDirectory(atPath: root.path) == [plan.folder.lastPathComponent])
  try fm.removeItem(at: plan.folder)
  try plan.publish()
  #expect(try Data(contentsOf: target) == asset.bytes)
  #expect(throws: (any Error).self) { try plan.publish() }
  #expect(try Data(contentsOf: target) == asset.bytes)
  #expect(try fm.contentsOfDirectory(atPath: root.path) == [plan.folder.lastPathComponent])
}

@Test func clipAttachmentRestoreRejectsRedirectedParentAndFinalSymlink() throws {
  let fm = FileManager.default
  let root = try restoreTestFolder()
  defer { try? fm.removeItem(at: root) }
  let parent = root.appendingPathComponent("parent", isDirectory: true)
  let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
  try fm.createDirectory(at: parent, withIntermediateDirectories: false)
  let plan = try ClipAttachmentRestore([restoreAsset("/old/文档.pdf")], parent: parent)
  try fm.moveItem(at: parent, to: elsewhere)
  try fm.createSymbolicLink(at: parent, withDestinationURL: elsewhere)
  #expect(throws: (any Error).self) { try plan.publish() }
  #expect(try fm.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
  try fm.removeItem(at: URL(fileURLWithPath: parent.path, isDirectory: false))
  try fm.createDirectory(at: parent, withIntermediateDirectories: false)
  let link = URL(fileURLWithPath: plan.folder.path, isDirectory: false)
  try fm.createSymbolicLink(at: link, withDestinationURL: elsewhere)
  #expect(throws: (any Error).self) { try plan.publish() }
  #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == elsewhere.path)
  #expect(try fm.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
  #expect(try fm.contentsOfDirectory(atPath: parent.path) == [link.lastPathComponent])
}

@Test func clipAttachmentRestoreRejectsAmbiguousReferencesBeforePublication() throws {
  let root = try restoreTestFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let valid = restoreAsset("/old/a.txt")
  #expect(throws: (any Error).self) { try ClipAttachmentRestore([valid, valid], parent: root) }
  for raw in [
    "https://example.invalid/a", "file://example.invalid/a", "file:///a/../b",
    "file:///a/%2e%2e/b", "file:///a%2fb", "file:///a%00b", "file:///directory/",
    "file:///b?q", "file:///b#c", "file:///.file/id=123",
  ] {
    let bad = ClipAttachment(reference: Data(raw.utf8), bytes: Data([1]))
    #expect(throws: (any Error).self) { try ClipAttachmentRestore([valid, bad], parent: root) }
  }
  #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
}
