import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Qiqiao

private let secretLine = Mark(ink: .mosaic, points: [
  CGPoint(x: 0.02, y: 0.52), CGPoint(x: 0.98, y: 0.95),
])

private func sampleReport(_ digits: String = "438297") throws -> CGImage {
  let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 820, pixelsHigh: 360,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0))
  NSGraphicsContext.saveGraphicsState()
  defer { NSGraphicsContext.restoreGraphicsState() }
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  NSColor.white.setFill()
  CGRect(x: 0, y: 0, width: 820, height: 360).fill()
  let attributes: [NSAttributedString.Key: Any] = [
    .font: NSFont.monospacedSystemFont(ofSize: 48, weight: .semibold), .foregroundColor: NSColor.black,
  ]
  NSString(string: "REPORT 2026").draw(at: CGPoint(x: 56, y: 245), withAttributes: attributes)
  NSString(string: "PRIVATE " + digits).draw(at: CGPoint(x: 56, y: 60), withAttributes: attributes)
  return try #require(rep.cgImage)
}

private func encodedFixture(_ image: CGImage, type: UTType, properties: [CFString: Any]) throws -> Data {
  let data = NSMutableData()
  let output = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
  CGImageDestinationAddImage(output, image, properties as CFDictionary)
  try #require(CGImageDestinationFinalize(output))
  return data as Data
}

@Test func cleanExportAuditRejectsHiddenPreviewsAndPropagatesRecognitionFailures() throws {
  let report = try sampleReport()
  enum RecognitionFailure: Error { case unavailable }
  let png = try Flatten.encodePNG(report)
  #expect(throws: RecognitionFailure.unavailable) {
    _ = try EditorRedactionFinder.auditCleanExport(png, forbiddenSubstrings: ["438297"]) { _ in
      throw RecognitionFailure.unavailable
    }
  }
  // Compare files with the same visible pixels and no other private metadata.
  // ImageIO reports one frame for both, including the file with an embedded thumbnail.
  for type in [UTType.jpeg, .heic] {
    for embedded in [false, true] {
      let data = try encodedFixture(report, type: type, properties: [kCGImageDestinationEmbedThumbnail: embedded])
      let audit = try EditorRedactionFinder.auditCleanExport(data, forbiddenSubstrings: []) { _ in "" }
      #expect(audit.frameCount == 1)
      #expect(audit.hasSensitiveMetadata == embedded)
      #expect(audit.passed != embedded)
    }
  }
  let metadata: [(UTType, CFString, [CFString: Any])] = [
    (.png, kCGImagePropertyPNGDictionary, [kCGImagePropertyPNGDescription: "sample_438297"]),
    (.jpeg, kCGImagePropertyExifDictionary, [kCGImagePropertyExifUserComment: "sample_438297"]),
    (.jpeg, kCGImagePropertyGPSDictionary, [kCGImagePropertyGPSLatitude: 28.5, kCGImagePropertyGPSLatitudeRef: "N"]),
    (.jpeg, kCGImagePropertyIPTCDictionary, [kCGImagePropertyIPTCCaptionAbstract: "sample_438297"]),
  ]
  for (type, key, fields) in metadata {
    let data = try encodedFixture(report, type: type, properties: [key: fields])
    let audit = try EditorRedactionFinder.auditCleanExport(data, forbiddenSubstrings: []) { _ in "" }
    #expect(audit.hasSensitiveMetadata)
  }
}

@Test func safeMosaicStripsSourceMetadataAndThumbnailFromEveryEditorFormat() async throws {
  let marker = "PRIVATE-SOURCE-438297"
  let tagged = try encodedFixture(sampleReport(), type: .jpeg, properties: [
    kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: marker],
    kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 28.5, kCGImagePropertyGPSLatitudeRef: "N"],
    kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFImageDescription: marker],
    kCGImageDestinationEmbedThumbnail: true,
  ])
  let original = try EditorRedactionFinder.auditCleanExport(tagged, forbiddenSubstrings: ["438297"])
  #expect(original.hasSensitiveMetadata)
  #expect(original.leakedTokens == ["438297"])
  let input = try #require(CGImageSourceCreateWithData(tagged as CFData, nil))
  let metadata = try #require(CGImageSourceCopyPropertiesAtIndex(input, 0, nil) as? [CFString: Any])
  #expect(metadata[kCGImagePropertyGPSDictionary] != nil)
  #expect(String(describing: metadata).contains(marker))
  let source = try await ImageTools.decode(data: tagged)
  for format in ShelfImages.Format.allCases {
    let bytes = try await EditorExport.encode(source, marks: [secretLine], options: ShelfImages(format: format))
    let audit = try EditorRedactionFinder.auditCleanExport(bytes, forbiddenSubstrings: ["438297", marker])
    #expect(audit.passed)
    #expect(bytes.range(of: Data(marker.utf8)) == nil)
    let output = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(output, 0, nil))
    #expect(image.width == 820 && image.height == 360)
    #expect(try ImageReading.words(image).contains("2026"))
  }
}

@MainActor @Test func safeMosaicReplacesPriorOCRAndSharesOnlyFlatPixels() async throws {
  let source = try sampleReport()
  let raw = try Flatten.encodePNG(source)
  let clean = try await EditorExport.encode(source, marks: [secretLine], options: ShelfImages())
  let alternative = try await Flatten.png(sampleReport("957410"), marks: [secretLine])
  #expect(clean == alternative)
  let reader = EditorReading()
  defer { reader.clear() }
  reader.begin(source, marks: [])
  await reader.task?.value
  #expect(reader.text.contains("438297"))
  reader.begin(source, marks: [secretLine])
  #expect(reader.text.isEmpty)
  await reader.task?.value
  #expect(reader.text.contains("2026") && !reader.text.contains("438297"))

  let key = NSPasteboard.PasteboardType.png.rawValue
  let item = Clip(parts: [[key: raw]], title: "样本", source: "测试", size: raw.count)
  let index = ClipImageTextIndex()
  let before = await index.sync(entries: [item]) { _ in }
  #expect(before[item.id]?.contains("438297") == true)
  let replacement = item.replacing(parts: [[key: clean]], title: item.title, size: clean.count)
  let after = await index.sync(entries: [replacement]) { _ in }
  let text = try #require(after[item.id])
  #expect(text.contains("2026") && !text.contains("438297"))
  await index.reset()
  #expect(await index.snapshot().isEmpty)

  let board = NSPasteboard.withUniqueName()
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  let preview = EditorPreview(directory: folder.appendingPathComponent("Preview", isDirectory: true))
  defer {
    preview.close()
    board.releaseGlobally()
    try? FileManager.default.removeItem(at: folder)
  }
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  let target = folder.appendingPathComponent("sample.png")
  let dual = ShotDualDelivery(png: clean)
  await dual.deliver(save: { data in
    try await Editor.write(data, target)
    return target
  }, clipboard: ShotClipboard(board))
  #expect(dual.complete)
  #expect(try Data(contentsOf: target) == clean)
  #expect(board.data(forType: .png) == clean)
  #expect(board.data(forType: .fileURL) == nil && board.data(forType: .string) == nil)
  let pin = try await PinImage.render(source, marks: [secretLine])
  #expect(pin.png == clean)
  let pinnedText = try ImageReading.words(pin.preview)
  #expect(pinnedText.contains("2026") && !pinnedText.contains("438297"))
  try await preview.handoff(source, marks: [secretLine]) { file in
    let received = try Data(contentsOf: file)
    #expect(received == clean)
  }
  let style = EditorCanvasStyle(enabled: true, gradient: .mint)
  let styled = try await EditorExport.encode(source, marks: [secretLine], style: style, options: ShelfImages())
  #expect(styled != clean)
  try await preview.handoff(source, marks: [secretLine], style: style) { file in
    let received = try Data(contentsOf: file)
    #expect(received == styled)
  }
}

@Test func safeMosaicAtTransparentEdgeCannotAffectShadowOrBeautifiedCopy() async throws {
  let corner = Mark(ink: .mosaic, points: [.zero, CGPoint(x: 54.0 / 191, y: 41.0 / 103)])
  func pair(_ opaque: Bool) async throws -> [Data] {
    let c = try #require(CGContext(data: nil, width: 191, height: 103, bitsPerComponent: 8,
      bytesPerRow: 191 * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    c.clear(CGRect(x: 0, y: 0, width: 191, height: 103))
    c.setFillColor(red: 0, green: 0.45, blue: 0.2, alpha: 1)
    c.fill(CGRect(x: 80, y: 0, width: 111, height: 103))
    if opaque {
      c.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
      c.fill(CGRect(x: 0, y: 62, width: 54, height: 41))
    }
    let original = try #require(c.makeImage())
    let frame = try await Capture.regionCanvas(original, marks: [corner], shadow: true)
    let flat = try #require(Flatten.image(frame.image, marks: frame.marks))
    let size = CGSize(width: flat.width, height: flat.height)
    #expect(EditorColor.sample(flat, at: CGPoint(x: 43, y: 42), in: size, marks: [])?.alpha == 255)
    #expect(EditorColor.sample(flat, at: CGPoint(x: 110, y: 92), in: size, marks: [])?.alpha == 0)
    let styled = try await EditorExport.encode(original, marks: [corner],
      style: EditorCanvasStyle(enabled: true, gradient: .clear), options: ShelfImages())
    return [try Flatten.encodePNG(flat), styled]
  }
  let solid = try await pair(true)
  let transparent = try await pair(false)
  #expect(solid == transparent)
}
