import AppKit
import Testing

@testable import Qiqiao

private typealias DragTag = NSPasteboard.PasteboardType
private func dragClip(_ parts: [Clip.Part]) -> Clip {
  Clip(
    parts: parts, title: "合成拖放", source: "synthetic",
    size: parts.flatMap(\.values).reduce(0) { $0 + $1.count })
}

@Test @MainActor func clipDragRoundTripPreservesEveryRepresentationAndDuplicate() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let context = try #require(
    CGContext(
      data: nil, width: 2, height: 2, bitsPerComponent: 8,
      bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.setFillColor(red: 1, green: 0, blue: 0, alpha: 0.5)
  context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
  let cg = try #require(context.makeImage())
  let bitmap = NSBitmapImageRep(cgImage: cg)
  let png = try #require(bitmap.representation(using: .png, properties: [:]))
  let tiff = try #require(bitmap.representation(using: .tiff, properties: [:]))
  let image = [DragTag.png.rawValue: png, DragTag.tiff.rawValue: tiff]
  let rich = [
    DragTag.string.rawValue: Data("text".utf8),
    DragTag.html.rawValue: Data("<b>text</b>".utf8),
    DragTag.rtf.rawValue: Data(#"{\rtf1 text}"#.utf8),
  ]
  let link = [
    DragTag.URL.rawValue: Data("https://example.invalid/".utf8),
    DragTag.string.rawValue: Data("链接".utf8),
  ]
  let clip = dragClip([rich, image, link, rich])
  let before = board.changeCount
  let items = ClipDrag.writers(for: clip)
  #expect(board.changeCount == before)
  #expect(items.count == 4)
  #expect(items.first?.types == [.rtf, .html, .string])
  #expect(board.writeObjects(items))
  let reread = try #require(Clip.read(board, source: "synthetic"))
  #expect(reread.parts == clip.parts)
}

@Test @MainActor func clipDragRejectsWholeBatchBeforeWriting() throws {
  let part = [DragTag.string.rawValue: Data("text".utf8)]
  let valid = dragClip([part])
  #expect(throws: ClipDrag.Failure.expired) {
    try ClipDrag.validate(valid, now: valid.ordinaryDeadline)
  }
  var favorite = valid
  favorite.pinned = true
  try ClipDrag.validate(favorite, now: valid.ordinaryDeadline)
  let secret = dragClip([part, ["org.nspasteboard.ConcealedType": Data([1])]])
  #expect(throws: ClipDrag.Failure.protected) { try ClipDrag.validate(secret) }
  #expect(ClipDrag.writers(for: secret).isEmpty)
  let malformed: [Clip.Part] = [
    [:], ["example.unsupported": Data([1])], [DragTag.string.rawValue: Data([0xff])],
    [DragTag.png.rawValue: Data([0])], [DragTag.tiff.rawValue: Data([0])],
    [DragTag.rtf.rawValue: Data("text".utf8)], [DragTag.URL.rawValue: Data("/tmp/test".utf8)],
    [DragTag.fileURL.rawValue: Data("file://remote/tmp/test".utf8)],
    [DragTag.URL.rawValue: Data("file:///tmp/test".utf8)], [DragTag.string.rawValue: Data()],
  ]
  for bad in malformed {
    #expect(ClipDrag.writers(for: dragClip([part, bad, part])).isEmpty)
  }
  let many = dragClip(Array(repeating: part, count: 65))
  #expect(throws: ClipDrag.Failure.limit) { try ClipDrag.validate(many) }
  try ClipDrag.validate(dragClip(Array(repeating: part, count: 64)))
  let bytes = Data(repeating: 97, count: 1024 * 1024)
  let oversized = Clip(
    parts: Array(repeating: [DragTag.string.rawValue: bytes], count: 17),
    title: "", source: "", size: 1)
  #expect(throws: ClipDrag.Failure.limit) { try ClipDrag.validate(oversized) }
}

@Test @MainActor func clipDragFileReferencesAreExactAndRechecked() throws {
  let manager = FileManager.default
  let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try manager.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? manager.removeItem(at: root) }
  let file = root.appendingPathComponent("测试 #1.txt")
  try Data([1]).write(to: file)
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let part = [
    DragTag.fileURL.rawValue: file.dataRepresentation,
    DragTag.URL.rawValue: file.dataRepresentation,
  ]
  let path = [DragTag.string.rawValue: Data(file.path.utf8)]
  let clip = dragClip([path, part, [DragTag.fileURL.rawValue: root.dataRepresentation]])
  let writers = ClipDrag.writers(for: clip)
  #expect(writers.count == 3)
  #expect(writers.first?.types == [.string])
  #expect(board.writeObjects(writers))
  let reread = try #require(Clip.read(board, source: "synthetic"))
  #expect(reread.parts == clip.parts)
  try manager.removeItem(at: file)
  try ClipDrag.validate(clip, checkAccess: false)
  let remote = dragClip([[DragTag.fileURL.rawValue: Data("file://remote/test".utf8)]])
  #expect(throws: ClipDrag.Failure.inaccessible) {
    try ClipDrag.validate(remote, checkAccess: false)
  }
  #expect(throws: ClipDrag.Failure.inaccessible) { try ClipDrag.validate(clip) }
  #expect(ClipDrag.writers(for: clip).isEmpty)
}
