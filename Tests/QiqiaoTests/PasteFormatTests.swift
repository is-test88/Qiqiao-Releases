import AppKit
import Testing

@testable import Qiqiao

private typealias Tag = NSPasteboard.PasteboardType

private func sampleClip(_ parts: [Clip.Part]) -> Clip {
  Clip(
    parts: parts, title: "示例", source: "synthetic",
    size: parts.flatMap(\.values).reduce(0) { $0 + $1.count })
}

@Test func alwaysPlainPersistsInIndependentDomain() throws {
  let name = "local.qiqiao.pasteFormat." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  #expect(!PasteFormat.load(from: defaults))
  PasteFormat.save(true, to: defaults)
  let reopened = try #require(UserDefaults(suiteName: name))
  #expect(PasteFormat.load(from: reopened))
  PasteFormat.save(false, to: reopened)
  #expect(!PasteFormat.load(from: defaults))
}

@Test @MainActor func automaticFormatAndOneTimeOverrides() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let parts: [Clip.Part] = [
    [Tag.string.rawValue: Data("第一行".utf8), Tag.html.rawValue: Data("<b>第一行</b>".utf8)],
    [Tag.string.rawValue: Data("two".utf8), Tag.rtf.rawValue: Data(#"{\rtf1 two}"#.utf8)],
    [Tag.URL.rawValue: Data("https://example.invalid/".utf8)],
  ]
  let item = sampleClip(parts)
  let cases: [(PasteFormat, Bool, Bool)] = [
    (.automatic, false, false), (.plain, false, true), (.automatic, true, true),
    (.original, true, false), (.automatic, true, true),
  ]
  for (format, enabled, expected) in cases {
    let result = try #require(format.write(item, to: board, alwaysPlain: enabled))
    #expect(result.version == board.changeCount)
    #expect(result.plain == expected)
    if expected {
      #expect(board.pasteboardItems?.count == 1)
      #expect(board.string(forType: .string) == "第一行\ntwo\nhttps://example.invalid/")
      #expect(board.data(forType: .html) == nil)
      #expect(board.data(forType: .rtf) == nil)
      #expect(board.data(forType: .URL) == nil)
    } else {
      #expect(Clip.read(board, source: "synthetic")?.parts == parts)
    }
  }
}

@Test @MainActor func automaticFormatPreservesMixedOrUndecodablePayloads() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let text = Tag.string.rawValue
  let label = Data("示例".utf8)
  let file = Data("file:///tmp/synthetic.txt".utf8)
  let html = Data("<em>test</em>".utf8)
  let cases: [Clip.Part] = [
    [Tag.fileURL.rawValue: file, text: label],
    [Tag.URL.rawValue: file, text: label],
    [Tag.png.rawValue: Data([1, 2]), text: label],
    [Tag.tiff.rawValue: Data([3]), text: label],
    [Tag.html.rawValue: html],
    [Tag.html.rawValue: html, text: Data([0xff])],
    [Tag.html.rawValue: html, text: Data()],
  ]
  for part in cases {
    let item = sampleClip([[text: label], part])
    let result = try #require(PasteFormat.automatic.write(item, to: board, alwaysPlain: true))
    #expect(!result.plain)
    #expect(Clip.read(board, source: "synthetic")?.parts == item.parts)
  }
  let version = board.changeCount
  let unavailable = sampleClip([[Tag.html.rawValue: html]])
  let failed = PasteFormat.plain.write(unavailable, to: board, alwaysPlain: true)
  #expect(failed == nil)
  #expect(board.changeCount == version)
}
