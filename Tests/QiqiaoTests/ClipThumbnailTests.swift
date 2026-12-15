import AppKit
import Testing
import UniformTypeIdentifiers

@testable import Qiqiao

private func thumbnailFixture(
  _ type: UTType, orientation: Int = 1, width: Int = 80, height: Int = 40, frames: Int = 1
) throws -> Clip {
  let context = try #require(
    CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.clear(CGRect(x: 0, y: 0, width: width, height: height))
  context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
  let image = try #require(context.makeImage())
  let bytes = NSMutableData()
  let target = try #require(
    CGImageDestinationCreateWithData(bytes, type.identifier as CFString, frames, nil))
  for _ in 0..<frames {
    CGImageDestinationAddImage(
      target, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
  }
  try #require(CGImageDestinationFinalize(target))
  return Clip(parts: [[type.identifier: bytes as Data]], title: "", source: "", size: bytes.length)
}

@Test func clipThumbnailScalesAndOrientsAlphaWithoutUpscaling() async throws {
  for type in [UTType.png, .tiff] {
    for orientation in 1...8 {
      let clip = try thumbnailFixture(type, orientation: orientation)
      let image = try #require(await ClipThumbnail.decode(clip, pixels: 20))
      #expect(image.width == (orientation < 5 ? 20 : 10))
      #expect(image.height == (orientation < 5 ? 10 : 20))
      let canvas = try #require(
        CGContext(
          data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      let bytes = try #require(canvas.data).assumingMemoryBound(to: UInt8.self)
      let firstOpaque = [1, 4, 5, 6].contains(orientation)
      #expect(bytes[3] == (firstOpaque ? 255 : 0))
      #expect(
        bytes[(image.height - 1) * canvas.bytesPerRow + image.width * 4 - 1]
          == (firstOpaque ? 0 : 255))
    }
    let full = try #require(await ClipThumbnail.decode(thumbnailFixture(type), pixels: 1024))
    #expect(full.width == 80 && full.height == 40)
  }
}

@Test func clipThumbnailLimitsPixelsAndHandlesMalformedRepresentations() async throws {
  let wide = try thumbnailFixture(.png, width: 2000)
  let image = try #require(await ClipThumbnail.decode(wide, pixels: Int.max))
  #expect(image.width == 1536)
  let tiff = try thumbnailFixture(.tiff)
  let corrupt = Data([1, 2, 3])
  var mixed = tiff.parts[0]
  mixed[UTType.png.identifier] = corrupt
  let fallback = Clip(parts: [mixed], title: "", source: "", size: 0)
  #expect(await ClipThumbnail.decode(fallback, pixels: 64) != nil)
  let file = [NSPasteboard.PasteboardType.fileURL.rawValue: Data("file:///tmp/never-open.png".utf8)]
  for parts in [
    [file], [mixed.merging(file) { a, _ in a }], [mixed, mixed],
    [[UTType.png.identifier: corrupt]],
    [[UTType.png.identifier: tiff.parts[0][UTType.tiff.identifier]!]],
    [[UTType.png.identifier: Data(count: 16 * 1024 * 1024 + 1)]],
    try thumbnailFixture(.png, width: 16385, height: 4).parts,
    try thumbnailFixture(.tiff, frames: 2).parts,
  ] {
    let clip = Clip(parts: parts, title: "", source: "", size: 0)
    #expect(await ClipThumbnail.decode(clip, pixels: 32) == nil)
  }
  #expect(await ClipThumbnail.decode(wide, pixels: 0) == nil)
  let cancelled = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return await ClipThumbnail.decode(wide, pixels: 128)
  }
  #expect(await cancelled.value == nil)
}

@Test func readingLongImageKeepsDetailWithinThumbnailBudget() async throws {
  let tall = try thumbnailFixture(.png, width: 360, height: 5000)
  let image = try #require(await ClipThumbnail.readingImage(tall))
  #expect(image.height == 4096)
  #expect(image.width * image.height <= 1536 * 1536)
}
