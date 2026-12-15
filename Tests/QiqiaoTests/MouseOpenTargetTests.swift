import Darwin
import Foundation
import Testing

@testable import Qiqiao

struct MouseOpenTargetTests {
  private let fm = FileManager.default

  private func scratch() throws -> URL {
    let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    return folder
  }

  @Test func documentsAndFoldersResolveWithoutLaunchingAnything() throws {
    let folder = try scratch()
    defer { try? fm.removeItem(at: folder) }
    let dir = try MouseOpenTarget.capture(folder, kind: .folder)
    #expect(dir.valid && dir.name == folder.lastPathComponent)
    let resolved = try dir.resolve()
    #expect(resolved.url.resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path)
    for ext in ["TXT", "PDF", "jpg", "mp3", "mov"] {
      let url = folder.appendingPathComponent("文档 #1." + ext)
      try Data("sample".utf8).write(to: url)
      let original = try MouseOpenTarget.capture(url, kind: .document)
      #expect(original.valid && original.name == url.lastPathComponent)
      let data = try JSONEncoder().encode(original)
      let decoded = try JSONDecoder().decode(MouseOpenTarget.self, from: data)
      #expect(original == decoded)
      let access = try decoded.resolve()
      #expect(access.url.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path)
      #expect(throws: (any Error).self) { try MouseOpenTarget.capture(url, kind: .folder) }
    }
  }

  @Test func rejectsReplacementsMovesAndChangesToExecutableMode() throws {
    let folder = try scratch()
    defer { try? fm.removeItem(at: folder) }
    let url = folder.appendingPathComponent("sample.txt")
    let data = Data("sample".utf8)
    try data.write(to: url)
    let first = try MouseOpenTarget.capture(url, kind: .document)
    try data.write(to: url, options: .atomic)
    #expect(throws: (any Error).self) { try first.resolve() }
    let second = try MouseOpenTarget.capture(url, kind: .document)
    try #require(chmod(url.path, 0o700) == 0)
    #expect(throws: (any Error).self) { try second.resolve() }
    try #require(chmod(url.path, 0o600) == 0)
    let third = try MouseOpenTarget.capture(url, kind: .document)
    let child = folder.appendingPathComponent("other", isDirectory: true)
    try fm.createDirectory(at: child, withIntermediateDirectories: false)
    let moved = child.appendingPathComponent(url.lastPathComponent)
    try fm.moveItem(at: url, to: moved)
    #expect(throws: (any Error).self) { try third.resolve() }
    try fm.createSymbolicLink(at: url, withDestinationURL: moved)
    #expect(throws: (any Error).self) { try third.resolve() }
    #expect(throws: (any Error).self) { try MouseOpenTarget.capture(url, kind: .document) }
    let alias = folder.appendingPathComponent("alias", isDirectory: true)
    try fm.createSymbolicLink(at: alias, withDestinationURL: child)
    #expect(throws: (any Error).self) {
      try MouseOpenTarget.capture(alias.appendingPathComponent(url.lastPathComponent), kind: .document)
    }
  }

  @Test func rejectsPackagesLinksLaunchersAndDisguisedExecutables() throws {
    let root = try scratch()
    defer { try? fm.removeItem(at: root) }
    for ext in ["app", "bundle", "rtfd"] {
      let fake = root.appendingPathComponent("fake." + ext, isDirectory: true)
      try fm.createDirectory(at: fake, withIntermediateDirectories: false)
      #expect(throws: (any Error).self) { try MouseOpenTarget.capture(fake, kind: .folder) }
      #expect(throws: (any Error).self) { try MouseOpenTarget.capture(fake, kind: .application) }
    }
    for ext in ["command", "sh", "py", "scpt", "workflow", "shortcut", "url", "webloc", "app", "js"] {
      let file = root.appendingPathComponent("x." + ext)
      try Data("sample".utf8).write(to: file)
      #expect(throws: (any Error).self) { try MouseOpenTarget.capture(file, kind: .document) }
    }
    let fake = root.appendingPathComponent("fake.txt")
    for data in [Data("#!".utf8), Data([0xcf, 0xfa, 0xed, 0xfe]), Data([0x7f, 69, 76, 70])] {
      try data.write(to: fake)
      #expect(throws: (any Error).self) { try MouseOpenTarget.capture(fake, kind: .document) }
    }
    let hard = root.appendingPathComponent("linked.txt")
    try Data("sample".utf8).write(to: fake)
    try fm.linkItem(at: fake, to: hard)
    #expect(throws: (any Error).self) { try MouseOpenTarget.capture(hard, kind: .document) }
    let remote = try #require(URL(string: "file://example.invalid/tmp/sample.txt"))
    #expect(throws: (any Error).self) { try MouseOpenTarget.capture(remote, kind: .document) }
  }

  @Test func structuralValidationNeedsNoLiveFileAndRejectsDamagedBookmarks() throws {
    let root = try scratch()
    defer { try? fm.removeItem(at: root) }
    let file = root.appendingPathComponent("sample.txt")
    try Data("sample".utf8).write(to: file)
    let target = try MouseOpenTarget.capture(file, kind: .document)
    let data = try JSONEncoder().encode(target)
    try fm.removeItem(at: file)
    #expect(target.valid)
    #expect(throws: (any Error).self) { try target.resolve() }
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    for (key, value) in [
      ("bookmark", ""), ("bookmark", Data(repeating: 1, count: 32769).base64EncodedString()),
      ("bookmark", Data(repeating: 2, count: 512).base64EncodedString()),
      ("name", "../x.txt"), ("name", "x.command"), ("kind", "application"),
    ] {
      var changed = json
      changed[key] = value
      let bytes = try JSONSerialization.data(withJSONObject: changed)
      let broken = try JSONDecoder().decode(MouseOpenTarget.self, from: bytes)
      #expect(!broken.valid)
      #expect(throws: (any Error).self) { try broken.resolve() }
    }
  }

  @Test func verifiesSystemApplicationByReadingOnlyItsMetadataAndExecutableHeader() throws {
    let url = URL(fileURLWithPath: "/System/Applications/TextEdit.app", isDirectory: true)
    guard fm.fileExists(atPath: url.path) else { return }
    let target = try MouseOpenTarget.capture(url, kind: .application)
    #expect(target.valid && target.kind == .application)
    let access = try target.resolve()
    #expect(access.url.path == url.path)
    let bytes = try JSONEncoder().encode(target)
    let original = String(decoding: bytes, as: UTF8.self)
    let changed = original.replacingOccurrences(of: "com.apple.TextEdit", with: "com.example.Other")
    try #require(changed != original)
    let wrong = try JSONDecoder().decode(MouseOpenTarget.self, from: Data(changed.utf8))
    #expect(throws: (any Error).self) { try wrong.resolve() }
  }
}

extension MouseOpenTargetTests {
  @Test func applicationRequiresExecutableModeAndNativeHeaderOnEveryResolution() throws {
    let root = try scratch()
    defer { try? fm.removeItem(at: root) }
    let app = root.appendingPathComponent("Fixture.app", isDirectory: true)
    let contents = app.appendingPathComponent("Contents", isDirectory: true)
    let bin = contents.appendingPathComponent("MacOS", isDirectory: true)
    try fm.createDirectory(at: bin, withIntermediateDirectories: true)
    let fields = [
      "CFBundlePackageType": "APPL", "CFBundleIdentifier": "org.qiqiaofixture.Metadata",
      "CFBundleExecutable": "Fixture",
    ]
    try PropertyListEncoder().encode(fields).write(to: contents.appendingPathComponent("Info.plist"))
    let file = bin.appendingPathComponent("Fixture")
    // This fixture is only inspected. Never open it with Launch Services.
    try Data(contentsOf: URL(fileURLWithPath: "/usr/bin/true")).write(to: file)
    try #require(chmod(file.path, 0o700) == 0)
    let target = try MouseOpenTarget.capture(app, kind: .application)
    #expect(try target.resolve().url.lastPathComponent == "Fixture.app")
    try #require(chmod(file.path, 0o600) == 0)
    #expect(throws: (any Error).self) { try target.resolve() }
    #expect(throws: (any Error).self) { try MouseOpenTarget.capture(app, kind: .application) }
    try #require(chmod(file.path, 0o700) == 0)
    try Data("plain text".utf8).write(to: file)
    try #require(chmod(file.path, 0o700) == 0)
    #expect(throws: (any Error).self) { try target.resolve() }
    try fm.removeItem(at: file)
    try fm.createSymbolicLink(at: file, withDestinationURL: URL(fileURLWithPath: "/usr/bin/true"))
    #expect(throws: (any Error).self) { try target.resolve() }
  }
}
