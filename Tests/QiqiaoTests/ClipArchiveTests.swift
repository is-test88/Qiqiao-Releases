import AppKit
import Testing

@testable import Qiqiao

struct ClipArchiveTests {
  private typealias Tag = NSPasteboard.PasteboardType

  private func clip(_ parts: [Clip.Part], board: ClipBoard? = nil) -> Clip {
    var result = Clip(parts: parts, title: "合成\t记录\n第二行", source: "",
                      size: parts.flatMap(\.values).reduce(0) { $0 + $1.count })
    result.pinned = board != nil
    result.boardID = board?.id
    return result
  }

  private func reject(_ entries: [Clip], boards: [ClipBoard] = []) {
    do {
      try ClipArchive(entries: entries, boards: boards).validate()
      Issue.record("无效记录通过了校验")
    } catch {
      #expect(error is LocalizedError)
      #expect(error.localizedDescription.range(of: "[一-龥]", options: .regularExpression) != nil)
    }
  }

  @Test func snapshotKeepsBoardOrderAndFiltersOnlyExpiredUnpinnedRows() throws {
    let a = ClipBoard(name: "项目", tint: .mint)
    let b = ClipBoard(name: "蓝色", tint: .blue)
    let empty = ClipBoard(name: "空白", tint: .orange)
    let part = [Tag.string.rawValue: Data("正文".utf8)]
    let regular = clip([part])
    let first = clip([part], board: a)
    var starred = clip([part])
    starred.pinned = true
    let second = clip([part], board: b)
    let last = clip([part], board: a)
    let history = History(entries: [regular, first, starred, second, last], boards: [b, empty, a])
    let before = try ClipArchive.snapshot(history, boardID: nil, now: regular.created)
    #expect(before.entries.map(\.id) == history.entries.map(\.id))
    try before.validate()
    let all = try ClipArchive.snapshot(history, boardID: nil, now: regular.ordinaryDeadline)
    #expect(all.entries.map(\.id) == [first.id, starred.id, second.id, last.id])
    #expect(all.boards == history.boards)
    let selected = try ClipArchive.snapshot(history, boardID: a.id, now: regular.ordinaryDeadline)
    #expect(selected.entries.map(\.id) == [first.id, last.id])
    #expect(selected.boards == [a])
    let blank = try ClipArchive.snapshot(history, boardID: empty.id)
    #expect(blank.entries.isEmpty && blank.boards == [empty])
    #expect(throws: (any Error).self) { try ClipArchive.snapshot(history, boardID: UUID()) }
    #expect(history.entries.count == 5)
  }

  @MainActor @Test func realPrivatePasteboardRoundTripPreservesMixedRepresentations() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let rich = NSPasteboardItem()
    try #require(rich.setString("文本\n\t👩🏻‍💻", forType: .string))
    try #require(rich.setData(Data(#"{\rtf1 text}"#.utf8), forType: .rtf))
    try #require(rich.setData(Data("<b>text</b>".utf8), forType: .html))
    let color = NSPasteboardItem()
    let rgba = Data([7, 22, 230, 128])
    let native = try #require(NativeClipColor(rgba: rgba)?.encoded())
    try #require(color.setData(native, forType: .color))
    let image = NSPasteboardItem()
    let bitmap = try #require(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 4, bitsPerPixel: 32))
    bitmap.setColor(.red, atX: 0, y: 0)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    let tiff = try #require(bitmap.representation(using: .tiff, properties: [:]))
    try #require(image.setData(png, forType: .png))
    try #require(image.setData(tiff, forType: .tiff))
    board.clearContents()
    try #require(board.writeObjects([rich, color, image]))
    let item = try #require(Clip.read(board, source: "本地合成样本"))
    let archive = try ClipArchive.snapshot(History(entries: [item]), boardID: nil)
    let data = try PropertyListEncoder().encode(archive)
    let restored = try PropertyListDecoder().decode(ClipArchive.self, from: data)
    try restored.validate()
    let copy = try #require(restored.entries.first)
    #expect(copy.id == item.id && copy.created == item.created && copy.parts == item.parts)
    #expect(copy.parts.count == 3)
    #expect(copy.parts.contains { $0[Clip.nativeColorTag] == rgba })
    #expect(copy.title == item.title && copy.source == item.source && copy.size == item.size)
  }

  @Test func acceptsUnicodeLinksAndCountsReferencesWithoutOpeningOriginals() throws {
    let file = Data("file:///not-present-\(UUID().uuidString)/hello%20world".utf8)
    let part = [Tag.fileURL.rawValue: file, Tag.URL.rawValue: file]
    let link = [Tag.URL.rawValue: Data("https://example.invalid/文档".utf8)]
    let archive = ClipArchive(entries: [clip([part, link, part])], boards: [])
    try archive.validate()
    #expect(archive.fileCount == 2)
    for path in [
      "file://other.invalid/report", "file:///tmp/%2e%2e/x", "file:///tmp/a%2fb",
      "file:///tmp/a?query", "file:///tmp/%00", "https://example.invalid/", "file:relative",
    ] {
      reject([clip([[Tag.fileURL.rawValue: Data(path.utf8)]])])
    }
    reject([clip([[Tag.URL.rawValue: file]])])
    reject([clip([[Tag.fileURL.rawValue: file, Tag.URL.rawValue: Data("file:///other".utf8)]])])
    reject([clip([[Tag.fileURL.rawValue: file, "bookmark": Data([1])]])])
  }

  @Test func rejectsProtectedUnsupportedAndDamagedPartsAsAUnit() throws {
    let text = [Tag.string.rawValue: Data("ok".utf8)]
    let bad: [Clip.Part] = [
      [:], [Tag.string.rawValue: Data()], ["org.nspasteboard.ConcealedType": Data([1])], [Tag.string.rawValue: Data([0xff])],
      [Tag.color.rawValue: Data([1])], [Clip.nativeColorTag: Data([0, 0, 0, 255])],
      [Clip.nativeColorTag: Data([1, 2, 3, 4]), Tag.string.rawValue: Data("#010203".utf8)],
      [Tag.URL.rawValue: Data("not a URL".utf8)], [Tag.rtf.rawValue: Data("bad".utf8)],
      [Tag.png.rawValue: Data([1])], [Tag.tiff.rawValue: Data([1])],
    ]
    for part in bad { reject([clip([text, part, text])]) }
    reject([clip([])])
    reject([clip(Array(repeating: text, count: 65))])
    try ClipArchive(entries: [clip(Array(repeating: text, count: 64))], boards: []).validate()
  }

  @Test func rejectsDuplicateIDsBrokenMembershipAndUntrustedSizes() throws {
    let part = [Tag.string.rawValue: Data("abc".utf8)]
    let a = ClipBoard(name: "Test", tint: .blue)
    let b = ClipBoard(name: "test", tint: .pink)
    var item = clip([part])
    reject([item, item])
    reject([], boards: [a, a])
    reject([], boards: [a, b])
    item.boardID = a.id
    reject([item], boards: [a])
    item.pinned = true
    reject([item], boards: [b])
    for size in [Int.min, -1, 0, 2, 4, Int.max] {
      reject([Clip(parts: [part], title: "内容", source: "来源", size: size)])
    }
    reject([Clip(parts: [part], title: String(repeating: "字", count: 257), source: "", size: 3)])
    reject([Clip(parts: [part], title: "内容", source: "名字\n伪造", size: 3)])
    reject(Array(repeating: item, count: History.capacity + 1), boards: [a])
    let unit = [Tag.string.rawValue: Data(repeating: 65, count: 1024 * 1024)]
    reject([clip(Array(repeating: unit, count: 17))])
    let large = Array(repeating: unit, count: 16)
    reject((0..<5).map { _ in clip(large) })
  }
}
