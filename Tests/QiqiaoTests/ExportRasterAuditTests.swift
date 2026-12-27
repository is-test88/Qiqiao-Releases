import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import zlib

@testable import Qiqiao

@Test func largeScreenshotReadIsIndependentOfItsFileAndRejectsTruncation() throws {
  let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("capture.png")
  var reference = Data(repeating: 0x3d, count: LargeImageBuffer.threshold + 17)
  reference[reference.count - 1] = 0x42
  try reference.write(to: file)
  let input = ShelfImageInput(file)
  let snapshot = try input.verifiedData(maximumBytes: reference.count)
  let short = try FileHandle(forReadingFrom: file)
  defer { try? short.close() }
  try short.seek(toOffset: UInt64(reference.count - 1))
  #expect(throws: ShelfImages.Failure.self) { try LargeImageBuffer.read(short, length: 2) }
  let writer = try FileHandle(forWritingTo: file)
  try writer.truncate(atOffset: 0)
  try writer.close()
  try FileManager.default.removeItem(at: file)
  #expect(snapshot == reference)
  #expect(throws: ShelfImages.Failure.self) { try input.verify() }
}

@Test func boundedPNGEncoderPublishesOnlyACompleteRaster() throws {
  for high in [false, true] {
    let sample = try auditSample(highDepth: high)
    let expected = try Flatten.encodePNG(sample)
    let exact = try LargeImageBuffer.png(sample, limit: expected.count)
    #expect(exact == expected)
    #expect(ExportRasterAudit.isCleanPNG(exact))
    #expect(throws: CocoaError.self) { try LargeImageBuffer.png(sample, limit: expected.count - 1) }
  }
}

private func auditSample(_ width: Int = 320, _ height: Int = 155, highDepth: Bool = false) throws -> CGImage {
  let space = try #require(CGColorSpace(name: highDepth ? CGColorSpace.displayP3 : CGColorSpace.sRGB))
  let order: CGBitmapInfo = highDepth ? .byteOrder16Little : .byteOrder32Big
  let canvas = try #require(CGContext(data: nil, width: width, height: height,
    bitsPerComponent: highDepth ? 16 : 8, bytesPerRow: width * (highDepth ? 8 : 4),
    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | order.rawValue))
  canvas.setFillColor(red: 0.217, green: 0.538, blue: 0.815, alpha: 1)
  canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
  canvas.setFillColor(red: 0.83, green: 0.05, blue: 0, alpha: 1)
  canvas.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
  return try #require(canvas.makeImage())
}

private let cover = Mark(ink: .mosaic, points: [
  CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.9, y: 0.9),
])

private func bigEndian<T: FixedWidthInteger>(_ value: T) -> Data {
  withUnsafeBytes(of: value.bigEndian) { Data($0) }
}

private func pngChunk(_ name: String, payload: Data) -> Data {
  let content = Data(name.utf8) + payload
  let crc = content.withUnsafeBytes { crc32_z(0, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
  return bigEndian(UInt32(payload.count)) + content + bigEndian(UInt32(crc))
}

// These files still decode as a single ordinary image. OCR of its visible pixels
// alone cannot detect an attached copy of the original.
private func checkRaster(_ data: Data, clean: Bool) throws {
  let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
  #expect(CGImageSourceGetCount(source) == 1)
  _ = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  #expect(ExportRasterAudit.hasOnlyPrimaryImage(data, source: source) == clean)
  let result = try EditorRedactionFinder.auditCleanExport(data, forbiddenSubstrings: []) { _ in "" }
  #expect(result.passed == clean)
  #expect(result.hasSensitiveMetadata != clean)
}

@Test func pngRejectsPrivatePixelsAndRebuildsUntrustedCacheAtOriginalDepth() async throws {
  for high in [false, true] {
    let image = try auditSample(highDepth: high)
    let original = try await Flatten.png(image, marks: [])
    // Use an unmarked high-depth image for old-cache preservation, and an
    // actual mosaic for the 8-bit replay. Both have a separate attached image.
    let clean = try await Flatten.png(high ? auditSample(320, 154, highDepth: true) : image,
      marks: high ? [] : [cover])
    try checkRaster(clean, clean: true)
    #expect(ExportRasterAudit.isCleanPNG(clean))
    for position in [33, clean.count - 12] {
      var injected = clean
      injected.insert(contentsOf: pngChunk("qiQq", payload: original), at: position)
      #expect(injected.range(of: original) != nil)
      try checkRaster(injected, clean: false)
      #expect(!ExportRasterAudit.isCleanPNG(injected))
      let restored = try ExportRasterAudit.cleanPNG(injected)
      #expect(restored == clean)
      #expect(restored.range(of: original) == nil)
      #expect(ExportRasterAudit.isCleanPNG(restored))
      let source = try #require(CGImageSourceCreateWithData(restored as CFData, nil))
      let output = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
      #expect(output.width == 320 && output.height == (high ? 154 : 155))
      #expect(output.bitsPerComponent == (high ? 16 : 8))
      #expect(output.colorSpace == CGColorSpace(name: high ? CGColorSpace.displayP3 : CGColorSpace.sRGB))
    }
    var secondStream = clean
    secondStream.insert(contentsOf: pngChunk("IDAT", payload: original), at: clean.count - 12)
    try checkRaster(secondStream, clean: false)
    #expect(!ExportRasterAudit.isCleanPNG(clean + original))
    #expect(!ExportRasterAudit.isCleanPNG(clean.dropLast()))
  }
}

@Test func pngCacheDiscardsInvisibleRGBEvenInAnOrdinarySingleFrameFile() throws {
  // The unfiltered scanline is [0, 205, 215, 236, 0, 244, 117, 19, 255].
  // The first pixel's RGB is recoverable from the file despite alpha zero.
  let header = bigEndian(UInt32(2)) + bigEndian(UInt32(1)) + Data([8, 6, 0, 0, 0])
  let deflated = Data([120, 156, 99, 56, 123, 253, 13, 195, 151, 82, 225, 255, 0, 24, 46, 5, 12])
  let bytes = Data([137, 80, 78, 71, 13, 10, 26, 10]) + pngChunk("IHDR", payload: header)
    + pngChunk("IDAT", payload: deflated) + pngChunk("IEND", payload: Data())
  func raw(_ file: Data) throws -> [UInt8] {
    let source = try #require(CGImageSourceCreateWithData(file as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    return Array(try #require(image.dataProvider?.data) as Data)
  }
  #expect(ExportRasterAudit.isCleanPNG(bytes))
  #expect(try raw(bytes) == [205, 215, 236, 0, 244, 117, 19, 255])
  let restored = try ExportRasterAudit.cleanPNG(bytes)
  #expect(try raw(restored) == [0, 0, 0, 0, 244, 117, 19, 255])
}

@Test func jpegAuditsMarkersAfterScanAndStopsAtTheFirstEndMarker() async throws {
  let source = try auditSample()
  let options = ShelfImages(format: .jpeg)
  let clean = try await EditorExport.encode(source, marks: [cover], options: options)
  let original = try await EditorExport.encode(source, marks: [], options: options)
  try checkRaster(clean, clean: true)
  #expect(throws: CocoaError.self) { try ExportRasterAudit.cleanPNG(clean) }
  try checkRaster(clean + original, clean: false)
  // A COM between the scan and EOI is valid JPEG framing. APP15 is private.
  let positions: [(Int, UInt8)] = [
    (clean.count - 2, 0xfe), (2, 0xef), (clean.count - 2, 0xc4), (clean.count - 2, 0xdb),
  ]
  for (position, marker) in positions {
    var injected = clean
    let header = Data([0xff, marker]) + bigEndian(UInt16(original.count + 2))
    injected.insert(contentsOf: header + original, at: position)
    try checkRaster(injected, clean: false)
  }

  // Multiple real scans are normal for progressive JPEG. Reject comments
  // between them as well as after the last scan.
  let buffer = NSMutableData()
  let destination = try #require(CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil))
  let settings = [kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: true]]
  CGImageDestinationAddImage(destination, source, settings as CFDictionary)
  try #require(CGImageDestinationFinalize(destination))
  let progressive = buffer as Data
  let scan = Data([0xff, 0xda])
  let first = try #require(progressive.range(of: scan))
  let last = try #require(progressive.range(of: scan, options: .backwards))
  try #require(first.lowerBound < last.lowerBound)
  try checkRaster(progressive, clean: true)
  var midScan = progressive
  let marker = Data([0xff, 0xfe]) + bigEndian(UInt16(original.count + 2))
  midScan.insert(contentsOf: marker + original, at: last.lowerBound)
  try checkRaster(midScan, clean: false)
}

@Test func heicAuditAcceptsTiledImagesButRejectsUnreferencedTailAndExtraBoxes() async throws {
  for width in [320, 1920] {
    let source = try auditSample(width, width == 320 ? 155 : 1080)
    let clean = try await EditorExport.encode(source, marks: [cover], options: ShelfImages(format: .heic))
    let original = try await Flatten.png(source, marks: [])
    try checkRaster(clean, clean: true)
    for kind in ["free", "mdat", "uuid"] {
      let box = bigEndian(UInt32(original.count + 8)) + Data(kind.utf8) + original
      try checkRaster(clean + box, clean: false)
    }
    // The file also has a valid outer length if the extra bytes are placed
    // inside mdat. They belong to none of the image or grid item extents.
    let marker = try #require(clean.range(of: Data("mdat".utf8)))
    let start = marker.lowerBound - 4
    var extended = clean + original
    let size = extended.count - start
    if extended[start..<marker.lowerBound].elementsEqual([0, 0, 0, 1]) {
      extended.replaceSubrange(marker.upperBound..<(marker.upperBound + 8), with: bigEndian(UInt64(size)))
    } else {
      extended.replaceSubrange(start..<marker.lowerBound, with: bigEndian(UInt32(size)))
    }
    try checkRaster(extended, clean: false)

    // Also extend the final tile's extent. The original image still must
    // not be accepted as an unframed suffix of a coded picture.
    let location = try #require(clean.range(of: Data("iloc".utf8))).upperBound
    let version = Int(clean[location])
    let count = Int(clean[location + 6]) * 256 + Int(clean[location + 7])
    try #require(version <= 1 && count > version)
    let end = location + 8 + (count - version) * (14 + 2 * version)
    let oldSize = clean[(end - 4)..<end].reduce(0) { $0 << 8 | Int($1) }
    extended.replaceSubrange((end - 4)..<end, with: bigEndian(UInt32(oldSize + original.count)))
    try checkRaster(extended, clean: false)
  }
}
