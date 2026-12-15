import AppKit
import CryptoKit
import Testing

@testable import Qiqiao

@MainActor struct ClipMigrationAttachmentTests {
  private func wait(_ flow: ClipMigration) async throws {
    let end = ContinuousClock.now.advanced(by: .seconds(30))
    while flow.busy {
      try #require(ContinuousClock.now < end)
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  @Test func clipAttachmentSnapshotSurvivesSourceReplacementAndUndo() async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: root) }
    let model = Model(
      historyStore: Vault(.history, directory: root, testKey: SymmetricKey(size: .bits256)))
    let flow = model.clipMigration
    let tag = NSPasteboard.PasteboardType.fileURL.rawValue
    let first = root.appendingPathComponent("草稿.txt")
    let second = root.appendingPathComponent("保留.txt")
    let original = Data("选择时的内容".utf8)
    try original.write(to: first)
    try Data().write(to: second)
    let clips = [first, second].map { url in
      let ref = Data(url.absoluteString.utf8)
      return Clip(parts: [[tag: ref]], title: url.lastPathComponent, source: "访达", size: ref.count)
    }
    model.history = History(entries: clips)
    let package = root.appendingPathComponent("copy.qqclip")
    let password = UUID().uuidString
    flow.begin(exporting: true)
    flow.capture(model, urls: [first])
    try await wait(flow)
    try #require(flow.attachmentBytes == original.count)
    try Data("同路径新内容".utf8).write(to: first, options: .atomic)
    flow.capture(model, urls: [second])
    try await wait(flow)
    try #require(flow.attachmentCount == 2)
    flow.password = password
    flow.confirmation = password
    flow.export(model, to: package)
    try await wait(flow)
    try #require(flow.applied)
    model.history = History(entries: [clips[1]])
    func prepare() async throws {
      flow.begin(exporting: false)
      flow.read(package)
      try await wait(flow)
      flow.password = password
      flow.unlock()
      try await wait(flow)
      flow.plan(model)
      try await wait(flow)
    }
    try await prepare()
    try #require(flow.restoreCount == 1 && flow.preview?.duplicates == 1)
    flow.restore(model, to: second)
    try await wait(flow)
    #expect(!flow.applied && flow.restoredFolder == nil && model.history.entries.count == 1)
    flow.restore(model, to: root)
    try await wait(flow)
    try #require(flow.canUndo)
    let folder = try #require(flow.restoredFolder)
    let restored = folder.appendingPathComponent(first.lastPathComponent)
    #expect(try manager.contentsOfDirectory(atPath: folder.path) == [first.lastPathComponent])
    #expect(try Data(contentsOf: restored) == original)
    #expect(try Data(contentsOf: first) != original)
    #expect(model.history.entries.last?.parts.first?[tag] == Data(restored.absoluteString.utf8))
    flow.undo(model)
    try await wait(flow)
    #expect(model.history.entries.map(\.id) == [clips[1].id])
    #expect(try Data(contentsOf: restored) == original)
    try await prepare()
    flow.restore(model, to: root)
    try await wait(flow)
    try #require(flow.applied)
    try await prepare()
    #expect(flow.restoreCount == 0 && flow.preview?.conflicts == 1 && flow.preview?.added == 0)
    flow.reset()
    #expect(flow.restoredFolder == nil && flow.attachmentCount == 0 && flow.restoreCount == 0)
  }
}

@Test func clipAttachmentMaximumBatchRoundTrip() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }
  let tag = NSPasteboard.PasteboardType.fileURL.rawValue
  let assets = (0..<256).map { index in
    ClipAttachment(
      reference: Data(
        URL(fileURLWithPath: "/sample/\(index)/笔记.txt", isDirectory: false).absoluteString.utf8),
      bytes: Data(repeating: UInt8(index), count: 65536))
  }
  let entries = assets.map { item in
    Clip(
      parts: [[tag: item.reference]], title: "笔记.txt", source: "合成样本", size: item.reference.count)
  }
  let archive = ClipArchive(entries: entries, boards: [], attachments: assets)
  let password = UUID().uuidString
  let sealed = try ClipArchiveCipher.seal(archive, password: password)
  let decoded = try ClipArchiveCipher.open(sealed, password: password)
  let merge = try ClipMerge(decoded, into: History())
  let restore = try ClipAttachmentRestore(decoded.assets(for: merge.result.entries), parent: root)
  let history = try merge.result.relinkingImportedFiles(restore.destinations, after: 0)
  try restore.publish()
  try #require(history.entries.count == 256)
  try #require(try fm.contentsOfDirectory(atPath: restore.folder.path).count == 256)
  for (item, expected) in zip(history.entries, assets) {
    let target = try #require(ClipFiles(item).entries.first?.url)
    try #require(try Data(contentsOf: target) == expected.bytes)
  }
}

// Fixed v2 interoperability sample, created outside Swift with plistlib and Node crypto.
@Test func clipMigrationV2ReadsIndependentFrozenPackage() throws {
  let base64 = """
    UVFDTElQAAKKBaL97iLdtHj7Ue432UW7GBI1xarRIGjnoc9dTk+1uDHEwFC12TrTAFP6qtjx3rofvfPv
    umJImxB73+LNKnsSUtD48D+CP65xEladHmWJ3xnihwU4EFUzojDSoD38x46USh4E81ealS5uxL0B/Xpj
    LprxfHATSqvKxjJBix3FyRca9BZAN2McMgNBImIM65ZXWFldpVb+dUCA8QN8ydG0Q9pbKrFwdZ6oH5vL
    NeAH18sJDukJUkut/bsedYLAcWcge7HQjZ8vR34eFYvyHOy8A0B9W3dudhjb8lW7mtf0+cPU3V8CmYuu
    LUwHt06jeMXpO3B/gON7q64eK3LHRJ2pwCo+oETEAmayF8iesx8T9z7ZTYBfEP7l+hky1rOeUZhhJcg8
    eIo+T/oNN6abntduBt5znowxWJxAPmoJ2qTnc9YJeTYR35rkWwQiadoQXCJU+bHYskmTHlhIfYdLQOLz
    pt50BAlRJg==
    """
  let data = try #require(Data(base64Encoded: base64, options: .ignoreUnknownCharacters))
  let archive = try ClipArchiveCipher.open(data, password: "fixture-only-七巧")
  let ref = Data("file:///example/fixture.txt".utf8)
  #expect(archive.attachments == [ClipAttachment(reference: ref, bytes: Data([0, 1, 255, 97]))])
  let plan = try ClipMerge(archive, into: History())
  #expect(plan.added == 1 && plan.files == 1)
  #expect(archive.assets(for: plan.result.entries) == archive.attachments)
}
