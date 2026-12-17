import AppKit
import ImageIO
import Testing
@testable import Qiqiao

private func transparentPNGData() -> Data {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 12, pixelsHigh: 12,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  rep.setColor(.clear, atX: 0, y: 0)
  rep.setColor(.systemBlue, atX: 5, y: 5)
  return rep.representation(using: .png, properties: [:])!
}

private func tiffData() -> Data {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 12, pixelsHigh: 12,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  return rep.representation(using: .tiff, properties: [:])!
}

@MainActor
@Test func clipRestorePreservesDeterministicRichTypeOrderForChatAppsAndEditors() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }

  // 1. Transparent PNG + TIFF + string: PNG must always be advertised before TIFF and string
  let png = transparentPNGData()
  let tiff = tiffData()
  let imagePart: Clip.Part = [
    NSPasteboard.PasteboardType.string.rawValue: Data("image.png".utf8),
    NSPasteboard.PasteboardType.tiff.rawValue: tiff,
    NSPasteboard.PasteboardType.png.rawValue: png,
  ]
  let imageClip = try #require(Clip.assemble([imagePart], source: "WeChat"))
  #expect(imageClip.restoreVersion(to: board) != nil)
  let imageItem = try #require(board.pasteboardItems?.first)
  let pngIdx = try #require(imageItem.types.firstIndex(of: .png))
  let tiffIdx = try #require(imageItem.types.firstIndex(of: .tiff))
  let strIdx = try #require(imageItem.types.firstIndex(of: .string))
  #expect(pngIdx < tiffIdx && tiffIdx < strIdx)
  let restoredPNG = try #require(imageItem.data(forType: .png))
  let source = try #require(CGImageSourceCreateWithData(restoredPNG as CFData, nil))
  let cgImage = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  #expect(cgImage.alphaInfo != .none && cgImage.alphaInfo != .noneSkipLast && cgImage.alphaInfo != .noneSkipFirst)

  // 2. Word / Figma editable HTML + RTF + plain fallback:
  // Note AppKit synthesizes plain-text flavor immediately after RTF registration,
  // so verify RTF precedes string and HTML-only Figma object precedes string.
  let figmaHTML = #"<meta charset='utf-8'><span data-metadata="<!--(figmeta)synth-meta(/figmeta)-->">Frame</span>"#
  let figmaPart: Clip.Part = [
    NSPasteboard.PasteboardType.string.rawValue: Data("Frame".utf8),
    NSPasteboard.PasteboardType.html.rawValue: Data(figmaHTML.utf8),
  ]
  let figmaClip = try #require(Clip.assemble([figmaPart], source: "Figma"))
  #expect(figmaClip.restoreVersion(to: board) != nil)
  let figmaItem = try #require(board.pasteboardItems?.first)
  let htmlIdx = try #require(figmaItem.types.firstIndex(of: .html))
  let figmaPlainIdx = try #require(figmaItem.types.firstIndex(of: .string))
  #expect(htmlIdx < figmaPlainIdx)
  #expect(figmaItem.string(forType: .html) == figmaHTML)

  let rtf = #"{\rtf1\ansi {\b Bold}}"#
  let wordPart: Clip.Part = [
    NSPasteboard.PasteboardType.string.rawValue: Data("Bold".utf8),
    NSPasteboard.PasteboardType.rtf.rawValue: Data(rtf.utf8),
  ]
  let wordClip = try #require(Clip.assemble([wordPart], source: "Word"))
  #expect(wordClip.restoreVersion(to: board) != nil)
  let wordItem = try #require(board.pasteboardItems?.first)
  let rtfIdx = try #require(wordItem.types.firstIndex(of: .rtf))
  let wordPlainIdx = try #require(wordItem.types.firstIndex(of: .string))
  #expect(rtfIdx < wordPlainIdx)
  #expect(wordItem.string(forType: .rtf) == rtf)
}

@MainActor
@Test func clipPayloadNormalizesFileReferenceURLAndPreservesChineseSpaces() throws {
  let tmpDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("qiqiao-r2b-\(UUID().uuidString)", isDirectory: true)
  let chineseDir = tmpDir.appendingPathComponent("测试 文件夹", isDirectory: true)
  try FileManager.default.createDirectory(at: chineseDir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: tmpDir) }
  let fileURL = chineseDir.appendingPathComponent("设计 方案 A.txt")
  try Data("hello".utf8).write(to: fileURL)

  // Obtain macOS Finder-style file-reference URL (`file:///.file/id=...`) via CFURL
  let cfRef = try #require(CFURLCreateFileReferenceURL(nil, fileURL as CFURL, nil)?.takeRetainedValue())
  let refString = CFURLGetString(cfRef) as String
  #expect(refString.hasPrefix("file:///.file/id="))

  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()
  let item = NSPasteboardItem()
  item.setString(refString, forType: .fileURL)
  item.setString(fileURL.lastPathComponent, forType: .string)
  #expect(board.writeObjects([item]))

  let clip = try #require(Clip.read(board, source: "Finder", scope: .skipMarked))
  let parsed = ClipFiles(clip)
  #expect(parsed.entries.count == 1)
  let resolved = try #require(parsed.entries.first?.url)
  #expect(resolved.lastPathComponent == "设计 方案 A.txt")
  #expect(!resolved.path.hasPrefix("/.file/id="))

  // Restore to board: .fileURL must precede .string so chat apps & Terminal receive file URL
  #expect(clip.restoreVersion(to: board) != nil)
  let restoredItem = try #require(board.pasteboardItems?.first)
  let fileIdx = try #require(restoredItem.types.firstIndex(of: .fileURL))
  let textIdx = try #require(restoredItem.types.firstIndex(of: .string))
  #expect(fileIdx < textIdx)
  try ClipDrag.validate(clip, checkAccess: true)
}

@MainActor
@Test func clipLargeSpreadsheet2150x29RoundTripsWithoutLoss() throws {
  let rows = 2150
  let cols = 29
  let line = (1...cols).map { "C\($0)" }.joined(separator: "\t")
  var lines: [String] = []
  lines.reserveCapacity(rows)
  for r in 1...rows {
    lines.append("R\(r)\t" + line.dropFirst(3))
  }
  let raw = lines.joined(separator: "\n")
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()
  board.setString(raw, forType: .string)

  let clip = try #require(Clip.read(board, source: "Excel", scope: .skipMarked))
  #expect(clip.restoreVersion(to: board) != nil)
  let restored = try #require(board.string(forType: .string))
  let restoredLines = restored.split(separator: "\n", omittingEmptySubsequences: false)
  #expect(restoredLines.count == rows)
  #expect(restoredLines.first?.split(separator: "\t").count == cols)
  #expect(restoredLines.last?.hasPrefix("R2150\t") == true)
}

@MainActor
@Test func pasteQueueRecoversAfterTemporaryCopyAndRejectsTargetSwitch() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }

  let model = Model()
  var clips: [Clip] = []
  for i in 1...4 {
    let c = try #require(Clip.assemble([[NSPasteboard.PasteboardType.string.rawValue: Data("条目\(i)".utf8)]], source: "Notes"))
    let added = model.history.add(c)
    #expect(added)
    clips.append(c)
  }
  // Enqueue 4 items in order: 1, 2, 3, 4
  model.queue.enqueue(contentsOf: clips.map(\.id))

  var firePaste: (@MainActor () -> Void)?
  var sameTarget = true
  let progress = QueueProgress(
    board: board,
    listen: { callback in
      firePaste = callback
      return { firePaste = nil }
    },
    focus: { { sameTarget } }
  )

  progress.start(model)
  #expect(progress.active)
  #expect(progress.pauseReason == nil)
  #expect(model.queue.ids.count == 4)
  #expect(board.string(forType: .string) == "条目1")

  // Paste item 1 successfully
  firePaste?()
  let firstDeadline = Date().addingTimeInterval(2.0)
  while model.queue.completed.isEmpty && Date() < firstDeadline {
    try await Task.sleep(for: .milliseconds(25))
  }
  #expect(model.queue.completed == [clips[0].id])
  #expect(model.queue.ids.count == 3)
  #expect(board.string(forType: .string) == "条目2")

  // Interrupt: user copies a temporary value into the clipboard
  board.clearContents()
  board.setString("临时插队内容", forType: .string)
  progress.reconcile(model)
  #expect(!progress.active)
  #expect(progress.pauseReason != nil)
  #expect(model.queue.ids.count == 3)
  #expect(model.queue.ids.first == clips[1].id)

  // Resume: restores item 2 to clipboard and re-arms listener
  progress.resume(model)
  #expect(progress.active)
  #expect(progress.pauseReason == nil)
  #expect(board.string(forType: .string) == "条目2")

  // Target changes mid-paste: must pause and NOT consume item 2
  sameTarget = false
  firePaste?()
  let targetDeadline = Date().addingTimeInterval(2.0)
  while progress.active && Date() < targetDeadline {
    try await Task.sleep(for: .milliseconds(25))
  }
  #expect(!progress.active)
  #expect(progress.pauseReason != nil)
  #expect(model.queue.ids.count == 3)
  #expect(model.queue.ids.first == clips[1].id)
}
