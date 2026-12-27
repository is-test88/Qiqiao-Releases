import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import zlib

@testable import Qiqiao

private func thumbnailPNG(_ width: Int, _ height: Int, bytes: [UInt8]) throws -> Data {
  let encoder = try PNGScanlines(width: width, height: height)
  try bytes.withUnsafeBytes {
    try encoder.append($0, rowBytes: width * 4, rows: height, premultiplied: false)
  }
  return try encoder.finish()
}

private func withThumbnailPNG(_ png: Data, _ body: (ShelfImageInput) throws -> Void) throws {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
  try png.write(to: file, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: file) }
  try body(ShelfImageInput(file))
}

@Test func stripThumbnailMatchesImageIODimensionsAndExactPixelCoverage() throws {
  // Odd sizes, fractional edge overlaps, ties and both orientations. Compare
  // to the platform for dimensions and an independent dense grid for pixels.
  for (w, h, edge) in [(7,5,4), (9,13,5), (10,7,4), (10,7,5), (5,4,3), (11,9,10), (5,5,1)] {
    var bytes: [UInt8] = []
    for i in 0..<(w * h) {
      bytes += [UInt8(i * 11 % 256), UInt8(i * 7 % 256), UInt8(255 - i % 256), [0,1,128,255][i % 4]]
    }
    try withThumbnailPNG(thumbnailPNG(w, h, bytes: bytes)) { input in
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: edge,
      ]
      let reference = try #require(CGImageSourceCreateThumbnailAtIndex(try input.source(), 0, options as CFDictionary))
      let result = try #require(try PNGStripThumbnail.image(input, edge: edge))
      let width = result.width, height = result.height
      #expect(width == reference.width && height == reference.height)
      #expect(result.bitsPerComponent == 8 && result.bitsPerPixel == 24 && result.alphaInfo == .none)
      let data = try #require(result.dataProvider?.data) as Data
      var expected = [UInt8](), actual = [UInt8]()
      for y in 0..<height {
        for x in 0..<width {
          for channel in 0..<3 {
            var sum = 0
            for iy in y*h..<(y+1)*h {
              for ix in x*w..<(x+1)*w {
                let i = (iy / height * w + ix / width) * 4
                let a = Int(bytes[i+3])
                sum += (Int(bytes[i+channel]) * a + 255 * (255-a) + 127) / 255
              }
            }
            expected.append(UInt8((sum + w * h / 2) / (w * h)))
            actual.append(data[y * result.bytesPerRow + 3 * x + channel])
          }
        }
      }
      #expect(actual == expected)
    }
  }
}

@Test func stripThumbnailRemovesCheckerboardAliasingAndFlattensWhite() throws {
  let width = 384, height = 216
  var bytes = [UInt8]()
  for i in 0..<(width * height) {
    let v: UInt8 = (i % width + i / width).isMultiple(of: 2) ? 0 : 255
    bytes += [v, v, v, i % width < width / 2 ? 255 : 0]
  }
  try withThumbnailPNG(thumbnailPNG(width, height, bytes: bytes)) { input in
    for format: ShelfImages.Format in [.jpeg, .heic] {
      let options = ShelfImages(format: format, edge: 64)
      let image = try options.pixels(input)
      let data = try #require(image.dataProvider?.data) as Data
      #expect(image.width == 64 && image.height == 36)
      let correct = (0..<36).allSatisfy { y in
        (0..<64).allSatisfy { x in
          (0..<3).allSatisfy { data[y * image.bytesPerRow + 3*x + $0] == (x < 32 ? 128 : 255) }
        }
      }
      #expect(correct)
      let encoded = try options.render(input)
      let source = try #require(CGImageSourceCreateWithData(encoded as CFData, nil))
      let raster = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
      #expect(CGImageSourceGetType(source) as String? == format.type.identifier)
      #expect(raster.width == image.width && raster.height == image.height)
    }
    let png = try ShelfImages(format: .png, edge: 64).pixels(input)
    #expect(png.alphaInfo == .premultipliedLast)
    #expect(try PNGStripThumbnail.image(input, edge: width) == nil)
  }
}

@Test func stripThumbnailHandlesDifferentFiltersAndRejectsCorruptTrailers() throws {
  let width = 32, height = 16
  var payload = Data()
  let encoder = try DeflateBlocks { payload.append($0) }
  for _ in 0..<height {
    try encoder.append(Data([0]) + Data(repeating: 255, count: width * 4))
  }
  try encoder.finish()
  func number(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }
  let chunk = Data("IDAT".utf8) + payload
  let crc = chunk.withUnsafeBytes { crc32_z(0, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
  var other = PNGScanlines.header(width: width, height: height) + number(payload.count) + chunk + number(Int(crc))
  other.append(contentsOf: [0,0,0,0,73,69,78,68,174,66,96,130])
  let options = ShelfImages(format: .jpeg, edge: 16)
  try withThumbnailPNG(other) { input in
    #expect(try PNGStripSource(input) != nil)
    let direct = try #require(try PNGStripThumbnail.image(input, edge: 16))
    #expect(direct.width == 16 && direct.height == 8)
    #expect((direct.dataProvider?.data as Data?) == Data(repeating: 255, count: 16 * 8 * 3))
    let image = try options.pixels(input)
    #expect(image.width == 16 && image.height == 8)
  }
  var invalid = try thumbnailPNG(width, height, bytes: .init(repeating: 255, count: width * height * 4))
  invalid[invalid.count - 1] ^= 1
  try withThumbnailPNG(invalid) { input in
    #expect(throws: ShelfImages.Failure.input(input.url.lastPathComponent)) { try options.pixels(input) }
    try other.write(to: input.url, options: .atomic)
    #expect(throws: ShelfImages.Failure.sourceChanged) { try options.pixels(input) }
  }
}

@Test func stripThumbnailKeepsColorManagedAndRotatedInputsOnImageIO() throws {
  for (depth, profile, type) in [(16, CGColorSpace.sRGB, UTType.png), (8, CGColorSpace.displayP3, .png),
                                  (8, CGColorSpace.sRGB, .jpeg)] {
    let space = try #require(CGColorSpace(name: profile))
    let info = CGImageAlphaInfo.premultipliedLast.rawValue
      | (depth == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
    let context = try #require(CGContext(data: nil, width: 128, height: 64, bitsPerComponent: depth,
      bytesPerRow: 0, space: space, bitmapInfo: info))
    context.setFillColor(red: 0.4, green: 0.2, blue: 0.7, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 128, height: 64))
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
    let settings = [kCGImagePropertyOrientation: type == .jpeg ? 6 : 1]
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), settings as CFDictionary)
    try #require(CGImageDestinationFinalize(destination))
    try withThumbnailPNG(data as Data) { input in
      #expect(try PNGStripThumbnail.image(input, edge: 64) == nil)
      let image = try ShelfImages(format: .jpeg, edge: 64).pixels(input)
      #expect(image.width == (type == .jpeg ? 32 : 64))
      #expect(image.height == (type == .jpeg ? 64 : 32))
    }
  }
}

@Test func stripThumbnailHonorsCancellation() async throws {
  let png = try thumbnailPNG(32, 16, bytes: .init(repeating: 128, count: 32 * 16 * 4))
  let task = Task.detached {
    try withThumbnailPNG(png) { input in
      withUnsafeCurrentTask { $0?.cancel() }
      _ = try ShelfImages(format: .heic, edge: 16).render(input)
    }
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}
