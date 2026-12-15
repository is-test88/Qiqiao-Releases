import AppKit
import Testing

@testable import Qiqiao

struct ClipAttachmentTests {
  private struct Legacy: Encodable {
    let entries: [Clip]
    let boards: [ClipBoard]
  }

  private func asset(_ name: String, bytes: Data = Data()) -> ClipAttachment {
    ClipAttachment(reference: Data("file:///missing-fixture/\(name)".utf8), bytes: bytes)
  }

  private func files(_ references: [ClipAttachment]) -> Clip {
    let parts = references.map { [NSPasteboard.PasteboardType.fileURL.rawValue: $0.reference] }
    return Clip(parts: parts, title: "合成文件", source: "",
                size: references.reduce(0) { $0 + $1.reference.count })
  }

  @Test func acceptsLegacyWithoutAttachmentsAndEmptyFileContent() throws {
    let a = asset("empty.txt")
    let entries = [files([a])]
    let old = try PropertyListEncoder().encode(Legacy(entries: entries, boards: []))
    var archive = try PropertyListDecoder().decode(ClipArchive.self, from: old)
    try archive.validate()
    #expect(archive.attachments == nil)
    #expect(archive.assets(for: entries).isEmpty)
    archive.attachments = [a]
    let encoded = try PropertyListEncoder().encode(archive)
    let decoded = try PropertyListDecoder().decode(ClipArchive.self, from: encoded)
    try decoded.validate()
    #expect(decoded.attachments == [a])
    #expect(decoded.assets(for: entries) == [a])
  }

  @Test func selectedFilesShareAttachmentsAndPreserveManifestOrder() throws {
    let a = asset("a", bytes: Data([1]))
    let b = asset("b", bytes: Data([2]))
    let c = asset("c", bytes: Data([3]))
    let referenceOnly = asset("ref")
    let first = files([a, b, a])
    let second = files([b, c])
    let third = files([referenceOnly])
    let archive = ClipArchive(entries: [first, second, third], boards: [], attachments: [c, b, a])
    try archive.validate()
    #expect(archive.fileCount == 6)
    #expect(archive.assets(for: []).isEmpty)
    #expect(archive.assets(for: [third]).isEmpty)
    #expect(archive.assets(for: [first, third]) == [b, a])
    #expect(archive.assets(for: [second, second]) == [c, b])
    #expect(archive.assets(for: [first, second]) == [c, b, a])
  }

  @Test func rejectsEmptyDuplicateDanglingAndNormalizedReferences() throws {
    let a = asset("a")
    let sameURL = asset("%61")
    let missing = asset("other")
    let plain = [NSPasteboard.PasteboardType.string.rawValue: missing.reference]
    let text = Clip(parts: [plain], title: "", source: "", size: missing.reference.count)
    var archive = ClipArchive(entries: [files([a]), text], boards: [])
    try archive.validate()
    let cases: [[ClipAttachment]] = [
      [], [a, a], [a, asset("a", bytes: Data([1]))], [sameURL], [a, missing],
    ]
    for invalid in cases {
      archive.attachments = invalid
      #expect(throws: (any Error).self) { try archive.validate() }
    }
    archive.attachments = [sameURL]
    #expect(archive.assets(for: archive.entries).isEmpty)
    let invalid = ClipAttachment(reference: Data("file://remote/x".utf8), bytes: Data())
    let remote = ClipArchive(entries: [files([invalid])], boards: [], attachments: [invalid])
    #expect(throws: (any Error).self) { try remote.validate() }
  }

  @Test func enforcesAttachmentCountAndAggregateByteLimits() throws {
    let all = (0...256).map { asset("file-\($0)") }
    let entries = stride(from: 0, to: all.count, by: 64).map {
      files(Array(all.dropFirst($0).prefix(64)))
    }
    var archive = ClipArchive(entries: entries, boards: [], attachments: Array(all.prefix(256)))
    try archive.validate()
    archive.attachments = all
    #expect(throws: (any Error).self) { try archive.validate() }

    let half = Data(repeating: 0x41, count: 8 * 1024 * 1024)
    let exact = [asset("file-0", bytes: half), asset("file-1", bytes: half)]
    archive.attachments = exact
    try archive.validate()
    archive.attachments = exact + [asset("file-2", bytes: Data([1]))]
    #expect(throws: (any Error).self) { try archive.validate() }
  }
}
