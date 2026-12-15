import AppKit
import Testing
import UniformTypeIdentifiers

@testable import Qiqiao

@MainActor private func exportPNG() throws -> Data {
  let bitmap = try #require(
    NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
  bitmap.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: 0, y: 0)
  bitmap.setColor(NSColor(deviceRed: 0, green: 0, blue: 0, alpha: 0), atX: 1, y: 0)
  return try #require(bitmap.representation(using: .png, properties: [:]))
}

@Test @MainActor func shelfContentCopyKeepsOrderedNativeItems() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let text = "保留空格  \n🍊"
  let link = try #require(URL(string: "https://example.org/a%20b?x=2&y=3#here"))
  let png = try exportPNG()
  let revision = try ShelfContentExport.copy(
    [.text(text), .link(link), .png(png), .text(text)], to: board)
  #expect(revision == board.changeCount)
  let items = try #require(board.pasteboardItems)
  try #require(items.count == 4)
  #expect(items[0].string(forType: .string) == text)
  #expect(items[1].string(forType: .URL) == link.absoluteString)
  #expect(items[1].string(forType: .string) == link.absoluteString)
  #expect(items[2].data(forType: .png) == png)
  #expect(items[3].string(forType: .string) == text)
  #expect(!items.contains { $0.types.contains(.fileURL) })
}

@Test @MainActor func shelfContentInvalidBatchKeepsOldPasteboard() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()
  try #require(board.setString("先前内容", forType: .string))
  let original = board.changeCount
  let batches: [[ShelfContent]] = [
    [], [.text("前一项有效"), .png(Data([1, 2, 3]))], [.text("")],
    [.text("a"), .link(URL(fileURLWithPath: "/tmp/never-export"))],
    Array(repeating: .text("x"), count: 33),
    Array(repeating: .text(String(repeating: "x", count: 1024 * 1024)), count: 17),
  ]
  for batch in batches {
    #expect(throws: (any Error).self) { try ShelfContentExport.copy(batch, to: board) }
    #expect(board.changeCount == original)
    #expect(board.string(forType: .string) == "先前内容")
  }
}

@MainActor private func exportedBytes(_ item: NSItemProvider, _ type: UTType, file: Bool = false)
  async throws -> Data
{
  try await withCheckedThrowingContinuation { continuation in
    if file {
      _ = item.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
        guard let url else {
          continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
          return
        }
        // NSItemProvider removes its copy when this callback returns.
        continuation.resume(with: Result { try Data(contentsOf: url) })
      }
    } else {
      _ = item.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
        if let data {
          continuation.resume(returning: data)
        } else {
          continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
        }
      }
    }
  }
}

@Test @MainActor func shelfContentDragRetainsEachFileAndNativeValue() async throws {
  let text = "第一行\n第二行 🍊"
  let link = try #require(URL(string: "https://example.org/%E8%89%B2?lang=zh"))
  let contents: [ShelfContent] = [.text(text), .link(link), .png(try exportPNG())]
  for content in contents {
    let provider: NSItemProvider
    let original: Data
    let type: UTType
    do {
      let asset = try ShelfAccess.materialize(content)
      original = try Data(contentsOf: asset.url)
      type = try #require(UTType(filenameExtension: asset.url.pathExtension))
      let other = asset.url.deletingLastPathComponent().appendingPathComponent("other.txt")
      #expect(
        ShelfContentExport.provider(asset.access, url: other).registeredTypeIdentifiers.isEmpty)
      provider = ShelfContentExport.provider(asset.access, url: asset.url)
      #expect(provider.suggestedName == asset.url.lastPathComponent)
    }
    // No card or shelf still owns the file. The provider must deliver both forms.
    let file = try await exportedBytes(provider, type, file: true)
    #expect(file == original)
    switch content {
    case .text:
      let string = try await exportedBytes(provider, .utf8PlainText)
      #expect(string == Data(text.utf8))
    case .link:
      let string = try await exportedBytes(provider, .utf8PlainText)
      let url = try await exportedBytes(provider, .url)
      #expect(string == Data(link.absoluteString.utf8))
      #expect(url == Data(link.absoluteString.utf8))
    case .png:
      let data = try await exportedBytes(provider, .png)
      #expect(data == original)
    }
  }
}

@Test @MainActor func shelfNativeSelectionNeverSilentlySkipsFiles() throws {
  let first = try ShelfAccess.materialize(.text("A"))
  let second = try ShelfAccess.materialize(.text("B"))
  let ordinary = URL(fileURLWithPath: "/tmp/example.txt")
  var shelf = Shelf(
    urls: [first.url, ordinary, second.url],
    accesses: [first.url: first.access, second.url: second.access])
  #expect(shelf.nativeContents([]) == nil)
  #expect(shelf.nativeContents(shelf.chosen([])) == nil)
  let group = shelf.chosen([second.url, first.url])
  #expect(shelf.nativeContents(group) == [.text("A"), .text("B")])
  shelf.missing.insert(first.url)
  #expect(shelf.nativeContents(group) == nil)
  shelf.missing.removeAll()
  shelf.accesses[first.url] = second.access
  #expect(shelf.nativeContents(group) == nil)
}
