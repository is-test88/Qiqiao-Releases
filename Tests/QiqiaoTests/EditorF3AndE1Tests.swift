import AppKit
import ImageIO
import Testing
@testable import Qiqiao

private func makeSensitiveSampleImage() -> CGImage {
  let width = 900
  let height = 380
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  NSColor.white.setFill()
  NSRect(x: 0, y: 0, width: width, height: height).fill()
  let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.monospacedSystemFont(ofSize: 28, weight: .semibold),
    .foregroundColor: NSColor.black,
  ]
  NSString(string: "PUBLIC-HEADER-OK").draw(at: NSPoint(x: 40, y: 310), withAttributes: attrs)
  NSString(string: "Phone: 13812345678").draw(at: NSPoint(x: 40, y: 230), withAttributes: attrs)
  NSString(string: "Email: alice@example.com").draw(at: NSPoint(x: 40, y: 150), withAttributes: attrs)
  NSString(string: "Key: sk-synth998877665544332211").draw(at: NSPoint(x: 40, y: 70), withAttributes: attrs)
  NSGraphicsContext.restoreGraphicsState()
  return rep.cgImage!
}

@Test func editorRedactionFinderSuggestsUndoableMasksAndExportsIrreversibleCleanCopy() async throws {
  let source = makeSensitiveSampleImage()
  let suggestions = try await EditorRedactionFinder.find(in: source)
  #expect(suggestions.count >= 3)
  let categories = Set(suggestions.map(\.category))
  #expect(categories.contains(.phone))
  #expect(categories.contains(.email))
  #expect(categories.contains(.secret))

  // User can deselect individual suggestions, apply, undo, and redo before export
  var editable = suggestions
  editable[0].selected = false
  var history = MarkHistory()
  let partialMarks = editable.filter(\.selected).map { $0.asMark() }
  history.change { $0.append(contentsOf: partialMarks) }
  #expect(history.marks.count == editable.count - 1)
  history.undo()
  #expect(history.marks.isEmpty)

  // Apply all suggestions and export clean PNG + JPEG copies
  let allMarks = suggestions.map { $0.asMark() }
  history.change { $0.append(contentsOf: allMarks) }
  let pngData = try await EditorExport.encode(source, marks: history.marks, options: ShelfImages(format: .png))
  let jpegData = try await EditorExport.encode(source, marks: history.marks, options: ShelfImages(format: .jpeg, quality: 90))

  // Verify exported files are single-frame, free of EXIF/GPS/IPTC/XMP metadata, and OCR cannot recover redacted secrets
  let forbidden = ["13812345678", "alice@example.com", "sk-synth998877665544332211"]
  let pngAudit = try EditorRedactionFinder.auditCleanExport(pngData, forbiddenSubstrings: forbidden)
  let jpegAudit = try EditorRedactionFinder.auditCleanExport(jpegData, forbiddenSubstrings: forbidden)
  #expect(pngAudit.frameCount == 1)
  #expect(!pngAudit.hasSensitiveMetadata)
  #expect(pngAudit.leakedTokens.isEmpty)
  #expect(jpegAudit.frameCount == 1)
  #expect(!jpegAudit.hasSensitiveMetadata)
  #expect(jpegAudit.leakedTokens.isEmpty)

  // Verify unredacted public header remains intact
  let exportedSrc = try #require(CGImageSourceCreateWithData(pngData as CFData, nil))
  let exportedImg = try #require(CGImageSourceCreateImageAtIndex(exportedSrc, 0, nil))
  let text = try ImageReading.words(exportedImg)
  #expect(text.contains("PUBLIC-HEADER-OK"))
}

@Test func editorBeautifyPresetsAndPixelRulerWorkAcrossDisplayScales() async throws {
  let source = makeSensitiveSampleImage() // 900 x 380 px
  let srcSize = CGSize(width: source.width, height: source.height)

  // 1. Disabled style preserves exact original dimensions
  var style = EditorCanvasStyle()
  #expect(style.outputSize(for: srcSize) == srcSize)

  // 2. Auto aspect with 48px padding
  style.enabled = true
  style.padding = 48
  style.cornerRadius = 14
  style.shadowRadius = 24
  style.gradient = .sky
  style.aspect = .auto
  #expect(style.outputSize(for: srcSize) == CGSize(width: 996, height: 476))

  // 3. Aspect presets (16:9, 4:3, 1:1, 4:5) always contain source + padding
  for preset in EditorCanvasStyle.AspectPreset.allCases where preset != .auto {
    style.aspect = preset
    let out = style.outputSize(for: srcSize)
    #expect(out.width >= 996 && out.height >= 476)
    let rendered = try #require(style.render(source))
    #expect(rendered.width == Int(out.width) && rendered.height == Int(out.height))
  }

  // 4. Exported styled PNG matches target dimensions cleanly
  style.aspect = .widescreen
  let styledPNG = try await EditorExport.encode(source, marks: [], style: style, options: ShelfImages(format: .png))
  let imgSrc = try #require(CGImageSourceCreateWithData(styledPNG as CFData, nil))
  let outImg = try #require(CGImageSourceCreateImageAtIndex(imgSrc, 0, nil))
  let expectedSize = style.outputSize(for: srcSize)
  #expect(outImg.width == Int(expectedSize.width) && outImg.height == Int(expectedSize.height))

  // 5. Pixel ruler measures original image pixels regardless of display scale (1x / 2x / 3x)
  let m1 = EditorRulerMeasurement(
    startUnit: CGPoint(x: 0.1, y: 0.2),
    endUnit: CGPoint(x: 0.5, y: 0.7),
    imageSize: CGSize(width: 1000, height: 600)
  )
  #expect(m1.deltaX == 400)
  #expect(m1.deltaY == 300)
  #expect(m1.distance == 500)
  #expect(m1.label.contains("400") && m1.label.contains("300") && m1.label.contains("500"))
}
