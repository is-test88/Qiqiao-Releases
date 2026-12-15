import Darwin
import Foundation
import Testing

@testable import Qiqiao

private func cycleFolder() throws -> URL {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  return folder
}

@Test func cycleFilePublishesNewAndReplacesOnlyConfirmedRevision() async throws {
  let folder = try cycleFolder()
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("我的窗口.JSON")
  let profile = CycleProfile()
  try CycleProfileFile.write(profile, to: file)
  #expect(try CycleProfileFile.read(file) == profile)
  let old = try FileHandle(forReadingFrom: file)
  defer { try? old.close() }
  let target = try CycleProfileFile.destination(file)
  var changed = profile
  changed.order = .name
  try await Task.detached { [changed] in try CycleProfileFile.write(changed, to: target) }.value
  #expect(try old.readToEnd() == profile.encoded())
  #expect(try CycleProfileFile.read(file) == changed)
  #expect(throws: (any Error).self) { try CycleProfileFile.write(profile, to: target) }
  #expect(try CycleProfileFile.read(file) == changed)
  #expect(
    try FileManager.default.contentsOfDirectory(atPath: folder.path) == [file.lastPathComponent])
}

@Test func cycleFileRejectsNewReplacedEditedOrRemovedTargetsAfterSavePanel() throws {
  let folder = try cycleFolder()
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("settings.json")
  let profile = CycleProfile()
  let absent = try CycleProfileFile.destination(file)
  let unrelated = Data("changed".utf8)
  try unrelated.write(to: file)
  #expect(throws: (any Error).self) { try CycleProfileFile.write(profile, to: absent) }
  #expect(try Data(contentsOf: file) == unrelated)
  let before = try CycleProfileFile.destination(file)
  try unrelated.write(to: file, options: .atomic)
  #expect(throws: (any Error).self) { try CycleProfileFile.write(profile, to: before) }
  #expect(try Data(contentsOf: file) == unrelated)
  let second = try CycleProfileFile.destination(file)
  try Data([1, 2]).write(to: file)
  #expect(throws: (any Error).self) { try CycleProfileFile.write(profile, to: second) }
  #expect(try Data(contentsOf: file) == Data([1, 2]))
  let removed = try CycleProfileFile.destination(file)
  try FileManager.default.removeItem(at: file)
  #expect(throws: (any Error).self) { try CycleProfileFile.write(profile, to: removed) }
  #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test func cycleFileRejectsAliasesHardLinksPipeAndDirectories() throws {
  let fm = FileManager.default
  let folder = try cycleFolder()
  defer { try? fm.removeItem(at: folder) }
  let original = folder.appendingPathComponent("original.json")
  let bytes = try CycleProfile().encoded()
  try bytes.write(to: original)
  let linked = folder.appendingPathComponent("link.json")
  let dangling = folder.appendingPathComponent("broken.json")
  let missing = folder.appendingPathComponent("missing.json")
  let pipe = folder.appendingPathComponent("pipe.json")
  let directory = folder.appendingPathComponent("folder.json", isDirectory: false)
  let alias = folder.appendingPathComponent("alias")
  try fm.createSymbolicLink(at: linked, withDestinationURL: original)
  try fm.createSymbolicLink(at: dangling, withDestinationURL: missing)
  try fm.createSymbolicLink(at: alias, withDestinationURL: folder)
  try fm.createDirectory(at: directory, withIntermediateDirectories: false)
  try #require(mkfifo(pipe.path, 0o600) == 0)
  let indirect = alias.appendingPathComponent("original.json")
  for url in [linked, dangling, pipe, directory, indirect] {
    #expect(throws: (any Error).self) { try CycleProfileFile.read(url) }
    #expect(throws: (any Error).self) { try CycleProfileFile.write(CycleProfile(), to: url) }
  }
  let hard = folder.appendingPathComponent("hard.json")
  try fm.linkItem(at: original, to: hard)
  for url in [hard, original] {
    #expect(throws: (any Error).self) { try CycleProfileFile.read(url) }
    #expect(throws: (any Error).self) { try CycleProfileFile.write(CycleProfile(), to: url) }
  }
  #expect(try fm.destinationOfSymbolicLink(atPath: linked.path) == original.path)
  #expect(!fm.fileExists(atPath: missing.path))
  #expect(try Data(contentsOf: original) == bytes)
}

@Test func cycleFileRejectsWrongExtensionRemoteMalformedAndOversizedFiles() throws {
  let folder = try cycleFolder()
  defer { try? FileManager.default.removeItem(at: folder) }
  let profile = CycleProfile()
  let wrong = folder.appendingPathComponent("not.json.txt")
  try profile.encoded().write(to: wrong)
  let large = folder.appendingPathComponent("large.json")
  let bytes = Data(repeating: 0, count: CycleProfile.maxBytes + 1)
  try bytes.write(to: large)
  let bad = folder.appendingPathComponent("bad.json")
  try Data("{}".utf8).write(to: bad)
  #expect(throws: (any Error).self) { try CycleProfileFile.read(bad) }
  for address in [
    "https://example.invalid/window.json", "file://example.invalid/window.json",
    "file:///tmp/invalid%00.json", bad.absoluteString + "?q", bad.absoluteString + "#fragment",
    wrong.absoluteString, large.absoluteString,
  ] {
    let url = try #require(URL(string: address))
    #expect(throws: (any Error).self) { try CycleProfileFile.read(url) }
    #expect(throws: (any Error).self) { try CycleProfileFile.write(profile, to: url) }
  }
  #expect(try Data(contentsOf: large) == bytes)
  #expect(try Data(contentsOf: bad) == Data("{}".utf8))
}
