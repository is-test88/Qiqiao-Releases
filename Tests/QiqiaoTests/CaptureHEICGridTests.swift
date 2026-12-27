import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Qiqiao

@Suite(.serialized)
struct CaptureHEICGridTests {
  // The right/bottom partial tiles, joint interiors and high-quality chroma
  // format must survive an independent full decode, not only metadata inspection.
  @Test(arguments: [85, 100], [0, 1])
  func captureGridMatchesImageIOAtBoundaries(quality: Int, odd: Int) throws {
    let width = 1570 + odd, height = 910 + odd
    var pixels = Data(count: width * height * 3)
    pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
      for i in 0..<(width * height) {
        let x = i % width, y = i / width
        bytes[3 * i] = UInt8(truncatingIfNeeded: 9 * x + y)
        bytes[3 * i + 1] = UInt8(truncatingIfNeeded: x + 11 * y)
        bytes[3 * i + 2] = UInt8(truncatingIfNeeded: x ^ y)
      }
    }
    let encoded = try verify(pixels, width: width, height: height, quality: quality)
    var corrupted = encoded
    let descriptor = try #require(encoded.range(of: Data("idat".utf8))).upperBound
    corrupted[descriptor + 2] ^= 1
    let altered = try #require(CGImageSourceCreateWithData(corrupted as CFData, nil))
    #expect(!ExportRasterAudit.hasOnlyPrimaryImage(corrupted, source: altered))
  }

  // A 55-line final row used to leave the preceding segment's last column
  // in the right-hand padding. Also cover an even-height control and a
  // final group with only one real tile and just two visible pixels.
  @Test(arguments: [(2047, 1079), (2047, 1080), (1026, 1025)])
  func shortFinalRowMatchesImageIOWithNoise(width: Int, height: Int) throws {
    let quality = 85
    var pixels = Data(count: width * height * 3)
    pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
      var seed: UInt32 = 351
      for i in bytes.indices {
        seed = seed &* 1_664_525 &+ 1_013_904_223
        bytes[i] = UInt8(truncatingIfNeeded: seed >> 24)
      }
    }
    let preview = try verify(pixels, width: width, height: height, quality: quality)
    let saved = try grid(pixels, width: width, height: height, quality: quality)
    #expect(preview.count == saved.count)
    #expect(preview == saved)
  }

  private func grid(_ pixels: Data, width: Int, height: Int, quality: Int) throws -> Data {
    let grid = try CaptureHEICGrid(width: width, height: height)
    return try #require(try ImageWriteStream.mappedData(limit: 12_000_000) {
      try grid.encode(pixels, quality: quality, into: $0)
    })
  }

  private func verify(_ pixels: Data, width: Int, height: Int, quality: Int) throws -> Data {
    let encoded = try grid(pixels, width: width, height: height, quality: quality)
    let reference = try ShelfCompression.raster(pixels, width: width, height: height, name: "")
    var native = Data()
    try ShelfCompressionSink { native.append($0) }
      .encode(reference, options: ShelfImages(format: .heic, quality: quality), name: "")
    func decode(_ data: Data) throws -> Data {
      let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
      try #require(ExportRasterAudit.hasOnlyPrimaryImage(data, source: source))
      let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
      try #require(image.width == width && image.height == height)
      let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
      let bitmap = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      bitmap.setBlendMode(.copy)
      bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      try #require(CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete)
      return Data(bytes: try #require(bitmap.data), count: width * height * 4)
    }
    let delivered = try decode(encoded), expected = try decode(native)
    #expect(delivered == expected)
    // Compare the entire coded tiles as well, including the black padding
    // outside the primary image's visible bounds.
    let actual = try #require(ExportRasterAudit.encodedRow(encoded, width: width, height: height, side: 512))
    let system = try #require(ExportRasterAudit.encodedRow(native, width: width, height: height, side: 512))
    try #require(actual.pictures.count == system.pictures.count)
    for index in actual.pictures.indices {
      #expect(actual.pictures[index] == system.pictures[index], "Tile \(index + 1)")
    }
    return encoded
  }

  @Test func captureGridChecksLimitsAndInputLengthBeforeEncoding() throws {
    for size in [(0, 10), (20, 0), (131073, 10), (1, Int.max), (10000, 10000)] {
      #expect(throws: ShelfImages.Failure.heicLayout) { try CaptureHEICGrid(width: size.0, height: size.1) }
    }
    let grid = try CaptureHEICGrid(width: 1937, height: 1080)
    #expect(throws: ShelfImages.Failure.heicLayout) {
      _ = try ImageWriteStream.withScratch(limit: 1, {
        try grid.encode(Data([0]), quality: 85, into: $0)
      }) { _, _ in Issue.record("Unexpected image") }
    }
  }
}
