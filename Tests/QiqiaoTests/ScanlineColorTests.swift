import CoreGraphics
import Foundation
import ImageIO
import Testing
import zlib

@testable import Qiqiao

private func colorDirectory() throws -> URL {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  return directory
}

private func colorFixture(_ profile: PNGScanlines.Profile, cell: [UInt8]) async throws -> Data {
  let color = try #require(CGColorSpace(name: profile.name))
  let bitmap = try #require(CGContext(data: nil, width: 35, height: 53, bitsPerComponent: 8,
    bytesPerRow: 0, space: color, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  let fill = try #require(CGColor(colorSpace: color, components: cell.map { CGFloat($0) / 255 } + [1]))
  bitmap.setFillColor(fill)
  bitmap.fill(CGRect(x: 0, y: 0, width: 29, height: 53))
  return try await Flatten.png(#require(bitmap.makeImage()), marks: [])
}

@Test func scanlineWideProfileAndMixedPageDeliveryKeepColorAndAlpha() async throws {
  let directory = try colorDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let wide = try await colorFixture(.displayP3, cell: [242, 15, 8])
  let narrow = try await colorFixture(.sRGB, cell: [65, 103, 54])
  let files = [directory.appendingPathComponent("p3.png"), directory.appendingPathComponent("srgb.png")]
  try wide.write(to: files[0])
  try narrow.write(to: files[1])
  #expect(ExportRasterAudit.isCleanPNG(wide))
  #expect(try ExportRasterAudit.cleanPNG(wide) == wide)
  let input = try #require(try PNGStripSource(ShelfImageInput(files[0])))
  #expect(input.profile == .displayP3)
  let thumbnail = try #require(try PNGStripThumbnail.image(ShelfImageInput(files[0]), edge: 24))
  #expect(thumbnail.colorSpace?.name == CGColorSpace.sRGB)
  let output = try await ShelfComposition(output: .collage, preservesTransparency: true).export(files, to: directory)
  let strip = try #require(try PNGStripSource(ShelfImageInput(output)))
  #expect(strip.profile == .displayP3)
  #expect(strip.height == 106 && strip.width == 35)
  var rgba = Data()
  try strip.readRows { rgba.append(contentsOf: $0) }
  #expect(Array(rgba.prefix(4)) == [242, 15, 8, 255])
  #expect(Array(rgba.suffix(4)) == [0, 0, 0, 0])

  // Independent ColorSync conversion via Quartz. sRGB green must not be
  // interpreted as its wider, more saturated P3 counterpart.
  let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
  let reference = try #require(CGContext(data: nil, width: 35, height: 53, bitsPerComponent: 8,
    bytesPerRow: 140, space: p3,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  let decoder = try #require(CGImageSourceCreateWithData(narrow as CFData, nil))
  let image = try #require(CGImageSourceCreateImageAtIndex(decoder, 0, nil))
  reference.draw(image, in: CGRect(x: 0, y: 0, width: 35, height: 53))
  let sample = try #require(reference.data).assumingMemoryBound(to: UInt8.self)
  for i in 0..<4 { #expect(abs(Int(rgba[35 * 53 * 4 + i]) - Int(sample[i])) <= 1) }
  let pdf = try await ShelfComposition(output: .pdf, preservesTransparency: true).export(files, to: directory)
  let doc = try #require(CGPDFDocument(pdf as CFURL))
  try #require(doc.numberOfPages == 2)
  for index in 1...2 {
    let page = try #require(doc.page(at: index))
    reference.clear(CGRect(x: 0, y: 0, width: 35, height: 53))
    reference.drawPDFPage(page)
    for i in 0..<4 { #expect(abs(Int(sample[i]) - Int(rgba[35 * 53 * 4 * (index - 1) + i])) <= 1) }
    #expect(sample[34 * 4 + 3] == 0)
  }

  var altered = wide
  let marker = try #require(altered.range(of: Data("iCCP".utf8)))
  altered[marker.upperBound + 1] ^= 1
  let end = try #require(altered.range(of: Data("IDAT".utf8))).lowerBound - 8
  let crc = altered[marker.lowerBound..<end].withUnsafeBytes {
    crc32_z(0, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
  }
  altered.replaceSubrange(end..<(end + 4), with: withUnsafeBytes(of: UInt32(crc).bigEndian) { Data($0) })
  #expect(try PNGStripSource(bytes: altered) == nil)
  #expect(!ExportRasterAudit.isCleanPNG(altered))
}

private actor ReportedPages {
  var pages = [Int]()
  func record(_ page: Int) { pages.append(page) }
}

@Test func scanlineAlternateFilterLaterInBatchDoesNotReplayProgress() async throws {
  let directory = try colorDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let first = directory.appendingPathComponent("one.png"), middle = directory.appendingPathComponent("two.png")
  let sample = try await colorFixture(.sRGB, cell: [6, 23, 12])
  try sample.write(to: first)
  // A second, valid encoder used the same header and PNG filter None.
  var deflated = Data()
  let blocks = try DeflateBlocks { deflated.append($0) }
  try blocks.append(Data([0, 11, 42, 77, 255]))
  try blocks.finish()
  func number(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) } }
  let chunk = Data("IDAT".utf8) + deflated
  let crc = chunk.withUnsafeBytes { crc32_z(0, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
  var other = PNGScanlines.header(width: 1, height: 1) + number(deflated.count) + chunk + number(Int(crc))
  other.append(contentsOf: [0,0,0,0,73,69,78,68,174,66,96,130])
  try other.write(to: middle)
  for output in [ShelfComposition.Output.pdf, .collage] {
    let log = ReportedPages()
    let result = try await ShelfComposition(output: output, preservesTransparency: true).export(
      [first, middle, first], to: directory) { value in await log.record(value) }
    #expect(await log.pages == [1, 2, 3])
    #expect(FileManager.default.fileExists(atPath: result.path))
  }
  #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 4)
}
