import AppKit
import Testing

@testable import Qiqiao

struct ClipAttachmentCaptureTests {
  private func directory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
  }

  private func archive(_ urls: [URL]) -> ClipArchive {
    let entries = urls.map { url in
      let raw = Data(url.absoluteString.utf8)
      return Clip(parts: [[NSPasteboard.PasteboardType.fileURL.rawValue: raw]],
                  title: "文件", source: "测试", size: raw.count)
    }
    return ClipArchive(entries: entries, boards: [])
  }

  @Test func capturesOnlySelectedPathsPreservingOriginalReferencesAndEmptyFiles() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("a b.txt")
    let missing = root.appendingPathComponent("missing")
    let empty = root.appendingPathComponent("empty")
    let alternate = try #require(URL(string: root.absoluteString + "%61%20b.txt"))
    let data = Data([0, 1, 255])
    try data.write(to: file)
    try Data().write(to: empty)
    var input = archive([missing, alternate, file, alternate, empty])
    #expect(try ClipAttachmentCapture.capture(input, selected: []).isEmpty)
    let result = try ClipAttachmentCapture.capture(input, selected: [empty, file])
    #expect(result.map(\.reference) == [alternate, file, empty].map { Data($0.absoluteString.utf8) })
    #expect(result.map(\.bytes) == [data, data, Data()])
    input.attachments = result
    try input.validate()
  }

  @Test func rejectsUnrelatedSelectionBeforeReadingAndComparesUTF8Exactly() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let missing = root.appendingPathComponent("missing")
    let composed = try #require(URL(string: root.absoluteString + "%C3%A9"))
    let decomposed = try #require(URL(string: root.absoluteString + "e%CC%81"))
    let input = archive([missing, composed])
    for extra in [decomposed, root.appendingPathComponent("other")] {
      do {
        _ = try ClipAttachmentCapture.capture(input, selected: [missing, extra])
        Issue.record("意外接受了不匹配的路径")
      } catch {
        #expect(error.localizedDescription.contains("导出范围"))
      }
    }
  }

  @Test func rejectsDirectoriesLinksAndFinderAliases() throws {
    let fm = FileManager.default
    let root = try directory()
    defer { try? fm.removeItem(at: root) }
    let file = root.appendingPathComponent("file")
    let alias = root.appendingPathComponent("alias")
    let link = root.appendingPathComponent("link")
    let parent = root.appendingPathComponent("parent")
    let hard = root.appendingPathComponent("hard")
    try Data([1]).write(to: file)
    let bookmark = try file.bookmarkData(options: .suitableForBookmarkFile)
    try URL.writeBookmarkData(bookmark, to: alias)
    try fm.createSymbolicLink(at: link, withDestinationURL: file)
    try fm.createSymbolicLink(at: parent, withDestinationURL: root)
    for url in [alias, link, root, parent.appendingPathComponent("file")] {
      #expect(throws: (any Error).self) {
        try ClipAttachmentCapture.capture(archive([url]), selected: [url])
      }
    }
    try fm.linkItem(at: file, to: hard)
    #expect(throws: (any Error).self) {
      try ClipAttachmentCapture.capture(archive([hard]), selected: [hard])
    }
  }

  @Test func enforcesAggregateByteAndItemLimits() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let big = root.appendingPathComponent("big")
    let extra = root.appendingPathComponent("extra")
    let limit = 16 * 1024 * 1024
    try Data(count: limit).write(to: big)
    try Data([1]).write(to: extra)
    let input = archive([big, extra])
    let valid = try ClipAttachmentCapture.capture(input, selected: [big])
    #expect(valid.first?.bytes.count == limit)
    #expect(throws: (any Error).self) {
      try ClipAttachmentCapture.capture(input, selected: [big, extra])
    }
    #expect(throws: (any Error).self) {
      try ClipAttachmentCapture.capture(input, selected: Array(repeating: extra, count: 257))
    }
  }

  @Test func refusesSameSizeReplacementBeforeFinalCheck() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("replace")
    try Data([1]).write(to: file)
    do {
      _ = try ClipArchiveFile.readAttachment(file, limit: 1) {
        try Data([2]).write(to: file, options: .atomic)
      }
      Issue.record("读取过程中替换文件后仍然成功")
    } catch {
      #expect(error.localizedDescription.contains("变化"))
    }
  }
}
