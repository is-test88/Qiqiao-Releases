import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Qiqiao

@Test(arguments: [85, 100])
func largeCaptureJPEGUsesTheSameScanAndMetadataAcrossRestartRows(quality: Int) throws {
  let width = 2_051, height = 2_049
  var rgb = Data(count: width * height * 3)
  rgb.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
    var seed: UInt32 = 381
    for i in raw.indices {
      seed = seed &* 1_664_525 &+ 1_013_904_223
      raw[i] = UInt8(truncatingIfNeeded: seed >> 24)
    }
  }
  let image = try ShelfCompression.raster(rgb, width: width, height: height, name: "sample")
  let settings = [kCGImageDestinationEmbedThumbnail: false,
                  kCGImageDestinationLossyCompressionQuality: Double(quality) / 100] as CFDictionary
  let original = NSMutableData()
  let destination = try #require(CGImageDestinationCreateWithData(
    original, UTType.jpeg.identifier as CFString, 1, nil))
  CGImageDestinationAddImage(destination, image, settings)
  try #require(CGImageDestinationFinalize(destination))
  let result = try #require(try JPEGWorkspace.bands(image, settings: settings))
  #expect(result == original as Data)
  let source = try #require(CGImageSourceCreateWithData(result as CFData, nil))
  #expect(ExportRasterAudit.hasOnlyPrimaryImage(result, source: source))
  let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  #expect(decoded.width == width && decoded.height == height)

  enum Rejected: Error { case write }
  var writes = 0
  let sink = ShelfCompressionSink { part in
    #expect(part.count <= 65_536)
    writes += 1
    if writes == 2 { throw Rejected.write }
  }
  #expect(throws: Rejected.write) {
    try sink.encode(image, options: ShelfImages(format: .jpeg, quality: quality), name: "sample")
  }
  #expect(writes == 2)
}

private func compressionFixture(width: Int = 4, height: Int = 2,
  profile: PNGScanlines.Profile = .sRGB, metadata: Bool = false,
  line: [UInt8] = [99,7,121,0, 0,0,0,0, 255,0,0,255, 0,255,0,0]) throws -> Data {
  var deflated = Data()
  let zip = try DeflateBlocks { deflated.append($0) }
  let row = Data([0]) + Data(line)
  for _ in 0..<height { try zip.append(row) }
  try zip.finish()
  var data = try #require(PNGScanlines.header(width: width, height: height, profile: profile))
  data.append(PNGScanlines.chunk("IDAT", deflated))
  if metadata { data.append(PNGScanlines.chunk("tEXt", Data("Comment\0private-trailing-data".utf8))) }
  data.append(PNGScanlines.chunk("IEND", Data()))
  return data
}

private func withCompressionInput(_ data: Data, _ body: (ShelfImageInput) throws -> Void) throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
  try data.write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  try body(ShelfImageInput(url))
}

@Test func jpegWorkspaceGrowthPreservesBytesAndRejectsOverflow() throws {
  let output = try #require(JPEGWorkspace.makeData())
  defer { withExtendedLifetime(output) {} }
  let allocator = try #require(CFGetAllocator(output))
  var storage = try #require(CFAllocatorAllocate(allocator, 300_000, 0))
  defer { CFAllocatorDeallocate(allocator, storage) }
  // Only the small initialized prefix is touched. Growing beyond the
  // reserved address range must keep it intact, even after a failed resize.
  for index in stride(from: 0, to: 300_000, by: 1023) {
    storage.storeBytes(of: UInt8(index % 192), toByteOffset: index, as: UInt8.self)
  }
  storage = try #require(CFAllocatorReallocate(allocator, storage, 257 * 1024 * 1024, 0))
  #expect(CFAllocatorReallocate(allocator, storage, Int.max, 0) == nil)
  for index in stride(from: 0, to: 300_000, by: 1023) {
    #expect(storage.load(fromByteOffset: index, as: UInt8.self) == UInt8(index % 192))
  }
}

@Test func compressionRemovesHiddenColorAndAveragesPremultipliedAlpha() throws {
  try withCompressionInput(compressionFixture()) { input in
    for edge: Int? in [nil, 100, 2] {
      let options = ShelfImages(format: .png, edge: edge)
      var output = Data()
      try options.render(input, capture: true) { output.append($0) }
      #expect(try options.render(input) == output)
      let raster = try #require(try PNGStripSource(bytes: output))
      var pixels = [UInt8]()
      try raster.readRows { pixels.append(contentsOf: $0) }
      if edge == 2 {
        #expect(raster.width == 2 && raster.height == 1)
        #expect(pixels == [0,0,0,0, 255,0,0,128])
      } else {
        #expect(raster.width == 4 && raster.height == 2)
        let line: [UInt8] = [0,0,0,0, 0,0,0,0, 255,0,0,255, 0,0,0,0]
        #expect(pixels == line + line)
      }
    }
  }
}

@Test func compressionConvertsDisplayP3ToSRGBWithoutChangingAlpha() throws {
  let pixel: [UInt8] = [89,158,201,128]
  let data = try compressionFixture(profile: .displayP3, line: Array(repeating: pixel, count: 4).flatMap { $0 })
  let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
  let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let origin = try #require(CGColor(colorSpace: p3, components: pixel.map { CGFloat($0) / 255 }))
  let converted = try #require(origin.converted(to: srgb, intent: .defaultIntent, options: nil)?.components)
  try withCompressionInput(data) { input in
    for edge: Int? in [nil, 2] {
      let output = try ShelfImages(format: .png, edge: edge).render(input)
      let image = try #require(try PNGStripSource(bytes: output))
      #expect(image.profile == .sRGB)
      try image.readRows { row in
        #expect(row[3] == 128)
        for channel in 0...2 {
          #expect(abs(CGFloat(row[channel]) - converted[channel] * 255) <= 2)
        }
      }
    }
  }
}

@Test(arguments: ShelfImages.Format.allCases)
func compressionRejectsCorruptionAndRestartsCleanlyForTrailingMetadata(_ format: ShelfImages.Format) throws {
  let options = ShelfImages(format: format, edge: 32)
  let line = Array(repeating: UInt8(255), count: 64 * 4)
  let data = try compressionFixture(width: 64, height: 48, metadata: true, line: line)
  try withCompressionInput(data) { input in
    #expect(try PNGStripSource(input) != nil)
    var result = Data()
    try options.render(input, capture: true) { result.append($0) }
    #expect(result.range(of: Data("private-trailing-data".utf8)) == nil)
    let source = try #require(CGImageSourceCreateWithData(result as CFData, nil))
    #expect(ExportRasterAudit.hasOnlyPrimaryImage(result, source: source))
    #expect(CGImageSourceGetType(source) as String? == format.type.identifier)
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.width == 32 && image.height == 24)
  }
  var damaged = data
  damaged[damaged.count - 1] ^= 1
  try withCompressionInput(damaged) { input in
    var bytes = 0
    #expect(throws: ShelfImages.Failure.input(input.url.lastPathComponent)) {
      try options.render(input) { bytes += $0.count }
    }
    #expect(bytes == 0)
  }
}

@Test(arguments: ShelfImages.Format.allCases)
func compressionPreservesSinkFailureAndRechecksSelectedRevision(_ format: ShelfImages.Format) throws {
  enum Refusal: Error, Equatable { case declined }
  let data = try compressionFixture(width: 64, height: 48, line: [UInt8](repeating: 127, count: 64 * 4))
  let options = ShelfImages(format: format, edge: 48)
  try withCompressionInput(data) { input in
    var calls = 0
    #expect(throws: Refusal.declined) {
      try options.render(input) { _ in calls += 1; throw Refusal.declined }
    }
    #expect(calls == 1)
    var replaced = false
    #expect(throws: ShelfImages.Failure.sourceChanged) {
      try options.render(input, capture: true) { _ in
        guard !replaced else { return }
        try data.write(to: input.url, options: .atomic)
        replaced = true
      }
    }
    #expect(replaced)
  }
}

@Test func partialCaptureRGBScratchFailureRestartsOnlyBeforeEncoding() throws {
  let stripe: [UInt8] = (0..<2051).flatMap { x -> [UInt8] in
    let sample = UInt8(x % 251)
    return [sample, 95, 171, sample]
  }
  let data = try compressionFixture(width: 2051, height: 2049, line: stripe)
  try withCompressionInput(data) { input in
    for edge: Int? in [1080, 1920, nil] {
      let strips = try #require(try ShelfCompression(input, edge: edge))
      let options = ShelfImages(format: .jpeg, edge: edge)
      let expected = try options.render(input)
      for budget: UInt64 in [0, 1 << 20] {
        let image = try #require(try strips.rgb(capture: true, scratchBudget: budget))
        var result = Data()
        try ShelfCompressionSink { result.append($0) }.encode(image, options: options, name: "sample")
        #expect(result == expected)
      }
    }
    let stale = try #require(try ShelfCompression(input, edge: nil))
    try data.write(to: input.url, options: .atomic)
    #expect(throws: ShelfImages.Failure.sourceChanged) { try stale.rgb(capture: true, scratchBudget: 1 << 20) }
  }
}

@Test(arguments: [ShelfImages.Format.jpeg, .heic])
func compressionLargeCaptureMatchesMemoryOnlyConversion(_ format: ShelfImages.Format) throws {
  let stripe = (0..<1024).flatMap { x -> [UInt8] in
    [UInt8(x % 197), 141, 198, x < 512 ? 0 : 180]
  }
  try withCompressionInput(compressionFixture(width: 1024, height: 768, line: stripe)) { input in
    let options = ShelfImages(format: format, quality: 85)
    let ordinary = try options.render(input)
    var captured = Data()
    try options.render(input, capture: true) { part in
      #expect(part.count <= 65_536)
      captured.append(part)
    }
    #expect(ordinary.count == captured.count)
    for data in [ordinary, captured] {
      let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
      #expect(ExportRasterAudit.hasOnlyPrimaryImage(data, source: source))
      let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
      #expect(image.width == 1024 && image.height == 768)
      let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))
      let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
        bytesPerRow: 4, space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.draw(image, in: CGRect(x: -245, y: -300, width: 1024, height: 768))
      let white = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
      #expect(white[0] > 245 && white[1] > 245 && white[2] > 245 && white[3] == 255)
    }
  }
}

@Test func compressionReorientsForeignJPEGAndDropsMetadata() throws {
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let context = try #require(CGContext(data: nil, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
  context.fill(CGRect(x: 0, y: 0, width: 48, height: 64))
  context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
  context.fill(CGRect(x: 48, y: 0, width: 48, height: 64))
  let marker = "external-private-description"
  let encoded = NSMutableData()
  let dest = try #require(CGImageDestinationCreateWithData(encoded, UTType.jpeg.identifier as CFString, 1, nil))
  let settings: [CFString: Any] = [
    kCGImagePropertyOrientation: 6, kCGImageDestinationEmbedThumbnail: true,
    kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFImageDescription: marker],
  ]
  CGImageDestinationAddImage(dest, try #require(context.makeImage()), settings as CFDictionary)
  try #require(CGImageDestinationFinalize(dest))
  try #require((encoded as Data).range(of: Data(marker.utf8)) != nil)
  try withCompressionInput(encoded as Data) { input in
    for format in ShelfImages.Format.allCases {
      let data = try ShelfImages(format: format, edge: 48).render(input)
      #expect(data.range(of: Data(marker.utf8)) == nil)
      let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
      #expect(ExportRasterAudit.hasOnlyPrimaryImage(data, source: source))
      let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
      #expect(image.width == 32 && image.height == 48)
      let sample = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      let p = try #require(sample.data?.assumingMemoryBound(to: UInt8.self))
      sample.draw(image, in: CGRect(x: -16, y: -36, width: 32, height: 48))
      #expect(p[0] > 225 && p[2] < 30)
      sample.draw(image, in: CGRect(x: -16, y: -12, width: 32, height: 48))
      #expect(p[2] > 225 && p[0] < 30)
    }
  }
}
