import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import Qiqiao

private struct Pin16Sample {
  let encoded: Data
  let visible: Data

  // Five scanlines cover None, Sub, Up, Average and Paeth. Preserve the
  // original hidden values in PNG predictors until the whole row is decoded.
  init(profile: PNGScanlines.Profile) throws {
    let width = 7, height = 5
    var header = try #require(PNGScanlines.header(width: width, height: height, profile: profile))
    var ihdr = header.subdata(in: 16..<29)
    ihdr[8] = 16
    header.replaceSubrange(8..<33, with: PNGScanlines.chunk("IHDR", ihdr))
    var bytes = header
    let writer = try DeflateBlocks { bytes.append(PNGScanlines.chunk("IDAT", $0)) }
    var previous = [UInt8](repeating: 0, count: width * 8)
    var safe = Data()
    for y in 0..<height {
      var raw = Data()
      for x in 0..<width {
        let alpha: [UInt16] = [0, 65535, 65535, 1, 256, 30000, 0]
        var pixel = Data()
        let samples = [UInt16(12_000 + x + y), UInt16(34_000 + x * 6), UInt16(51_000 + x), alpha[x]]
        for value in samples {
          pixel.append(UInt8(value >> 8))
          pixel.append(UInt8(truncatingIfNeeded: value))
        }
        raw.append(pixel)
        safe.append(alpha[x] == 0 ? Data(count: 8) : pixel)
      }
      var row = Data([UInt8(y)])
      for i in raw.indices {
        let left = i < 8 ? 0 : Int(raw[i - 8])
        let above = Int(previous[i])
        let corner = i < 8 ? 0 : Int(previous[i - 8])
        let prediction = left + above - corner
        let paeth = [left, above, corner].min { abs($0 - prediction) < abs($1 - prediction) }!
        let predictor = [0, left, above, (left + above) / 2, paeth][y]
        row.append(raw[i] &- UInt8(predictor))
      }
      try writer.append(row)
      previous = Array(raw)
    }
    try writer.finish()
    bytes.append(PNGScanlines.chunk("IEND", Data()))
    encoded = bytes
    visible = safe
  }
}

@Test(arguments: [PNGScanlines.Profile.sRGB, .displayP3])
func pin16RebuildPreservesPrecisionAndScrubsTransparentRGB(profile: PNGScanlines.Profile) throws {
  let sample = try Pin16Sample(profile: profile)
  let raster = try #require(PinRaster16(sample.encoded))
  let rebuilt: PinImage? = try raster.restored()
  let result = try #require(rebuilt)
  let final = try #require(PinRaster16(result.png))
  var bytes = Data()
  let preview = try final.thumbnail { bytes.append(contentsOf: $0) }
  #expect(bytes == sample.visible)
  #expect(preview.bitsPerComponent == 16 && preview.colorSpace?.name == profile.name)
  #expect(preview.width == 7 && preview.height == 5 && preview.alphaInfo == .premultipliedLast)
  let source = try #require(CGImageSourceCreateWithData(result.png as CFData, nil))
  let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  #expect(image.bitsPerComponent == 16 && image.colorSpace?.name == profile.name)
  #expect(ExportRasterAudit.isCleanPNG(result.png))
  let next: PinImage? = try final.restored()
  #expect(next?.png == result.png)

  var corrupt = result.png
  corrupt[corrupt.count - 1] ^= 1
  let bad = try #require(PinRaster16(corrupt))
  #expect(throws: PNGStripSource.Failure.corrupt) { try bad.restored() }
  var extra = result.png
  extra.append(result.png)
  let trailing = try #require(PinRaster16(extra))
  #expect(throws: PNGStripSource.Failure.corrupt) { try trailing.restored() }
}

@Test func pin16NativeCachePreservesIdentityAndRejectsReplacements() async throws {
  let w = 2113, h = 513
  let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
  let bitmap = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 16,
    bytesPerRow: w * 8, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
      CGBitmapInfo.byteOrder16Little.rawValue))
  bitmap.setFillColor(red: 0.25, green: 0.5, blue: 0.125, alpha: 0.75)
  bitmap.fill(CGRect(x: 0, y: 0, width: w, height: h))
  let image = try #require(bitmap.makeImage())
  let png = try Flatten.encodePNG(image)
  let native = try #require(PinRaster16(png))
  var expected = Data()
  _ = try native.thumbnail { expected.append(contentsOf: $0) }
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
    attributes: [.posixPermissions: 0o700])
  defer { try? FileManager.default.removeItem(at: directory) }
  let url = directory.appendingPathComponent("pin.png")
  let original = try PinCacheFile.store(png, at: url)
  let first = try await PinCacheFile.restore(url, expected: original)
  #expect(first.image.preview.width == 2048 && first.image.preview.height == 497)
  #expect(first.image.preview.bitsPerComponent == 16 && first.image.preview.colorSpace?.name == space.name)
  #expect(try Data(contentsOf: url) == png)
  let safe = try #require(PinRaster16(first.image.png))
  var actual = Data()
  _ = try safe.thumbnail { actual.append(contentsOf: $0) }
  #expect(actual == expected)
  let stamp = try PinCacheFile.store(first.image.png, at: url)
  let second = try await PinCacheFile.restore(url, expected: stamp)
  #expect(second.file == stamp && second.image.png == first.image.png)
  try first.image.png.write(to: url, options: .atomic)
  await #expect(throws: CocoaError.self) { try await PinCacheFile.restore(url, expected: stamp) }
}

@Test(arguments: [PNGScanlines.Profile.sRGB, .displayP3])
func pin16StripRenderingMatchesFullImageIOAtEveryAlpha(_ profile: PNGScanlines.Profile) throws {
  // Odd width, several strips and one short final strip. Include illegal
  // color under zero alpha and values that cannot survive an 8-bit roundtrip.
  let width = 509, height = 263
  let space = try #require(CGColorSpace(name: profile.name))
  let bitmap = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 16,
    bytesPerRow: width * 8, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
      CGBitmapInfo.byteOrder16Little.rawValue))
  let raw = try #require(bitmap.data).assumingMemoryBound(to: UInt16.self)
  var seed: UInt32 = 432
  for i in 0..<(width * height) {
    let alpha = UInt16(truncatingIfNeeded: i)
    for j in 0..<3 {
      seed = seed &* 1_664_525 &+ 1_013_904_223
      raw[i * 4 + j] = alpha == 0 ? 450 : UInt16(((seed >> 16) * UInt32(alpha)) / 65535)
    }
    raw[i * 4 + 3] = alpha
  }
  let source = try #require(bitmap.makeImage())
  let reference = try Flatten.encodePNG(#require(Flatten.image(source, marks: [])))
  let png = try #require(try Flatten.scanlines(source, marks: []))
  func rows(_ data: Data) throws -> Data {
    let raster = try #require(PinRaster16(data))
    var samples = Data()
    let preview = try raster.thumbnail { samples.append(contentsOf: $0) }
    #expect(preview.bitsPerComponent == 16 && preview.colorSpace?.name == profile.name)
    return samples
  }
  let result = try rows(png)
  #expect(result.count == width * height * 8)
  #expect(result.prefix(8) == Data(count: 8))
  #expect(try result == rows(reference))
  #expect(ExportRasterAudit.isCleanPNG(png))
}

@Test func pin16HorizontalGradientFitsTwelvePinsAcrossRestarts() async throws {
  // Neighboring samples vary slowly, but the starts of adjacent rows are
  // unrelated. A fixed Up filter used to turn 12 accepted pins into 10.
  let side = 1344
  let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
  let bitmap = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 16,
    bytesPerRow: side * 8, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
      CGBitmapInfo.byteOrder16Little.rawValue))
  let raw = try #require(bitmap.data).assumingMemoryBound(to: UInt16.self)
  var seed: UInt64 = 7_127_831
  func next() -> UInt16 {
    seed = 6_364_136_223_846_793_005 &* seed &+ 1_442_695_040_888_963_407
    return UInt16(truncatingIfNeeded: seed >> 48)
  }
  for y in 0..<side {
    var red = next(), green = next(), blue = next()
    for x in 0..<side {
      let i = (y * side + x) * 4
      raw[i] = red
      raw[i + 1] = green
      raw[i + 2] = blue
      raw[i + 3] = .max
      red &+= next() & 63
      green &+= next() & 63
      blue &+= next() & 63
    }
  }
  let image = try #require(bitmap.makeImage())
  let png = try Flatten.encodePNG(image)
  let fresh = try await PinImage.make(png)
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: file) }
  let identity = try PinCacheFile.store(fresh.png, at: file)
  let restored = try await PinCacheFile.restore(file, expected: identity)
  #expect(fresh.cost * 12 <= PinImage.maximumBytes)
  #expect(restored.image.cost <= fresh.cost)
  #expect(restored.image.preview.bitsPerComponent == 16)
  #expect(restored.image.preview.colorSpace?.name == space.name)
}

@Test(arguments: [PNGScanlines.Profile.sRGB, .displayP3])
func pin16OpaqueDeliveryHasSeparateEightBitRowsAndRetainsSource(_ profile: PNGScanlines.Profile) throws {
  let fixture = try Pin16Sample(profile: profile)
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
  try fixture.encoded.write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let file = ShelfImageInput(url)
  #expect(try PNGStripSource(file) == nil)
  let rgb = try #require(try PNGStripSource(rgbCapture: file))
  #expect(rgb.profile == profile)
  var pixels = Data()
  try rgb.readRows { pixels.append(contentsOf: $0) }
  let expected = stride(from: 0, to: fixture.visible.count, by: 2).map { index in
    let alpha = (index / 8) * 8 + 6
    if fixture.visible[alpha] == 0 && fixture.visible[alpha + 1] <= 128 { return UInt8.zero }
    let sample = Int(fixture.visible[index]) * 256 + Int(fixture.visible[index + 1])
    return UInt8((sample + 128) / 257)
  }
  #expect(pixels == Data(expected))
  #expect(throws: PNGStripSource.Failure.unsupported) { try rgb.sanitizedPNG() }
  #expect(try Data(contentsOf: url) == fixture.encoded)
  var corrupt = fixture.encoded
  corrupt[corrupt.endIndex - 1] ^= 1
  try corrupt.write(to: url, options: .atomic)
  let damaged = try #require(try PNGStripSource(rgbCapture: ShelfImageInput(url)))
  #expect(throws: PNGStripSource.Failure.corrupt) { try damaged.readRows { _ in } }
}
