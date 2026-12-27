import CoreGraphics
import CoreVideo
import Foundation
import IOSurface
import Testing

@testable import Qiqiao

@Test(arguments: [PNGScanlines.Profile.sRGB, .displayP3])
func pinPreviewProviderOutlivesWindowAndPreservesRows(_ profile: PNGScanlines.Profile) async throws {
  let w = 353, h = 199
  let writer = try PNGScanlines(width: w, height: h, profile: profile)
  for y in 0..<h {
    var row = [UInt8](repeating: 0, count: w * 4)
    for x in 0..<w {
      let i = x * 4
      row[i] = 255
      row[i + 1] = UInt8(y)
      row[i + 2] = UInt8(truncatingIfNeeded: x)
      row[i + 3] = x == 0 ? 0 : (x == w - 1 ? 127 : 255)
    }
    try row.withUnsafeBytes { try writer.append($0, rowBytes: w * 4, rows: 1, premultiplied: false) }
  }
  let png = try writer.finish()
  let image: CGImage
  do {
    let pin = try await PinImage.make(png)
    guard case .shared(let surface) = pin.display else {
      Issue.record("The native 8-bit capture allocated a separate preview")
      return
    }
    #expect(pin.png == png && pin.cost == png.count + surface.byteCount)
    image = pin.preview
  }
  #expect(image.width == w && image.height == h)
  #expect(image.colorSpace?.name == profile.name)
  #expect(image.alphaInfo == .premultipliedLast)
  // Read twice after releasing the pin. The row padding belongs to IOSurface.
  for _ in 0..<2 {
    let data = try #require(image.dataProvider?.data)
    let bytes = try #require(CFDataGetBytePtr(data))
    for y in [0, 1, 111, h - 1] {
      let row = bytes.advanced(by: image.bytesPerRow * y)
      #expect(row[0] == 0 && row[1] == 0 && row[2] == 0 && row[3] == 0)
      #expect(row[4] == 255 && row[5] == UInt8(y) && row[6] == 1 && row[7] == 255)
      #expect(row[w * 4 - 4] == 127 && row[w * 4 - 1] == 127)
    }
    withExtendedLifetime(data) {}
  }
  await #expect(throws: (any Error).self) { try await PinImage.make(png.dropLast(1)) }

  // The editor's ImageIO output may include system-generated cICP and
  // raster eXIf before IDAT. The canonical photo reader stays independent.
  let encoded = try Flatten.encodePNG(image)
  let rows = try #require(try PNGStripSource(pin: encoded, isScroll: false))
  #expect(rows.profile == profile && rows.componentDepth == 8)
  let other = try await PinImage.make(encoded)
  guard case .shared = other.display else {
    Issue.record("ImageIO pin escaped the bounded viewport")
    return
  }
  #expect(other.preview.colorSpace?.name == profile.name)
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let url = directory.appendingPathComponent("pin.png")
  let expected = try PinCacheFile.store(encoded, at: url)
  let recovered = try await PinCacheFile.restore(url, expected: expected)
  let canonical = try rows.sanitizedPNG()
  #expect(recovered.image.png == canonical)
  #expect(recovered.image.png.range(of: Data("eXIf".utf8)) == nil)
}

@Test func deepPinViewportFiltersFineLinesWithoutBandSeams() throws {
  let w = 637, h = 381
  let info = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
  let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
  var raw = [UInt16](repeating: 0, count: w * h * 4)
  for y in 0..<h {
    for x in 0..<w {
      let i = 4 * (y * w + x)
      raw[i] = x.isMultiple(of: 2) ? 0 : 50_000
      raw[i + 1] = UInt16(y * 100)
      raw[i + 2] = UInt16(x * 64)
      raw[i + 3] = 50_000
    }
  }
  let provider = try #require(CGDataProvider(data: raw.withUnsafeBytes { Data($0) } as CFData))
  let image = try #require(CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64,
    bytesPerRow: w * 8, space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
    decode: nil, shouldInterpolate: true, intent: .defaultIntent))
  let rect = CGRect(x: 11, y: 37, width: 593, height: 331)
  let tiles = PinSurface.Tiles(image)
  func next(_ crop: CGRect, _ size: CGSize) -> IOSurfaceRef? {
    if case .ready(let tile) = tiles.next(source: crop, pixels: size) { return tile }
    return nil
  }
  #expect(next(rect.offsetBy(dx: -12, dy: 0), rect.size) == nil)
  #expect(next(rect, .zero) == nil)
  for (width, height) in [(129, 72), (193, 109), (317, 177), (593, 331)] {
    let tile = try #require(next(rect, CGSize(width: width, height: height)))
    #expect(IOSurfaceGetPixelFormat(tile) == kCVPixelFormatType_64RGBALE)
    #expect(IOSurfaceGetWidth(tile) == width && IOSurfaceGetHeight(tile) == height)
    try #require(IOSurfaceLock(tile, .readOnly, nil) == KERN_SUCCESS)
    defer { IOSurfaceUnlock(tile, .readOnly, nil) }
    let pitch = IOSurfaceGetBytesPerRow(tile)
    var peak = SIMD4<Int>.zero
    for y in 0..<height {
      let row = IOSurfaceGetBaseAddress(tile).advanced(by: y * pitch).assumingMemoryBound(to: UInt16.self)
      for x in 8..<(width - 8) {
        let i = x * 4
        let red = width == 593 ? Int(raw[((y + 37) * w + x + 11) * 4]) : 25_000
        let green = Int(100 * (36.5 + (Double(y) + 0.5) * 331 / Double(height)))
        let blue = Int(64 * (10.5 + (Double(x) + 0.5) * 593 / Double(width)))
        let target = SIMD4(red, green, blue, 50_000)
        for c in 0..<4 { peak[c] = max(peak[c], abs(Int(row[i + c]) - target[c])) }
      }
    }
    if width == 593 {
      #expect(peak == .zero)
    } else {
      #expect(peak.x <= 512 && peak.y < 100 && peak.z < 64 && peak.w <= 4)
    }
  }
  // Pan by one source pixel so the two frames have opposite stripe phases.
  let first = try #require(next(rect, rect.size))
  let moved = rect.offsetBy(dx: 1, dy: 0)
  let second = try #require(next(moved, rect.size))
  #expect(first !== second)
  let third = try #require(next(moved, rect.size))
  #expect(first === third)
  do {
    IOSurfaceIncrementUseCount(second)
    defer { IOSurfaceDecrementUseCount(second) }
    for width in [593, 592] {
      let size = CGSize(width: width, height: 331)
      guard case .waitingForDisplay = tiles.next(source: rect, pixels: size) else {
        Issue.record("A busy frame must defer even when the viewport size has changed")
        return
      }
    }
  }
  let fourth = try #require(next(rect, rect.size))
  #expect(fourth === second && fourth !== third)
  for (surface, expected) in [(third, UInt16(0)), (fourth, UInt16(50_000))] {
    try #require(IOSurfaceLock(surface, .readOnly, nil) == KERN_SUCCESS)
    defer { IOSurfaceUnlock(surface, .readOnly, nil) }
    #expect(IOSurfaceGetBaseAddress(surface).load(as: UInt16.self) == expected)
  }
  tiles.discardSpare()
  let resumed = try #require(next(rect, rect.size))
  #expect(resumed !== third && resumed !== fourth)
}

@Test func deepPinRefinesTheLatestCropFromItsOriginalSamples() throws {
  let w = 1200, h = 816
  let info = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
  let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
  // A one-pixel stripe cannot survive a resample followed by an upscale.
  var pixels = [UInt16](repeating: 0, count: w * h * 4)
  for i in stride(from: 0, to: pixels.count, by: 4) {
    pixels[i] = (i / 4).isMultiple(of: 2) ? 0 : 48_001
    pixels[i + 3] = 51_101
  }
  let provider = try #require(CGDataProvider(data: pixels.withUnsafeBytes { Data($0) } as CFData))
  let image = try #require(CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64,
    bytesPerRow: w * 8, space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
    decode: nil, shouldInterpolate: true, intent: .defaultIntent))
  let tiles = PinSurface.Tiles(image)
  let crop = CGRect(x: 2, y: 7, width: 1184, height: 798)
  guard case .needsRefinement(let moving) = tiles.next(source: crop, pixels: crop.size, inMotion: true) else {
    Issue.record("A large moving crop needs a bounded intermediate frame")
    return
  }
  #expect(IOSurfaceGetPixelFormat(moving) == kCVPixelFormatType_64RGBALE)
  #expect(IOSurfaceGetWidth(moving) * IOSurfaceGetHeight(moving) * 8 <= 4 * 1024 * 1024)
  let final = crop.offsetBy(dx: 1, dy: 0)
  guard case .ready(let settled) = tiles.next(source: final, pixels: final.size) else {
    Issue.record("A settled crop must restore the full display resolution")
    return
  }
  #expect(IOSurfaceGetPixelFormat(settled) == kCVPixelFormatType_64RGBALE)
  try #require(IOSurfaceGetWidth(settled) == 1184 && IOSurfaceGetHeight(settled) == 798)
  try #require(IOSurfaceLock(settled, .readOnly, nil) == KERN_SUCCESS)
  defer { IOSurfaceUnlock(settled, .readOnly, nil) }
  try pixels.withUnsafeBytes { bytes in
    let start = try #require(bytes.baseAddress)
    for y in 0..<798 {
      let row = IOSurfaceGetBaseAddress(settled).advanced(by: y * IOSurfaceGetBytesPerRow(settled))
      try #require(memcmp(row, start.advanced(by: ((y + 7) * w + 3) * 8), 1184 * 8) == 0)
    }
  }
}
