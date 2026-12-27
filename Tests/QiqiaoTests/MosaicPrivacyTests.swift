import AppKit
import ImageIO
import Testing

@testable import Qiqiao

private typealias RGBA = (UInt8, UInt8, UInt8, UInt8)

// Write native top-left pixels, independently of the renderer's point rounding.
private func raster(_ w: Int, _ h: Int, pixel: (Int, Int) -> RGBA) throws -> CGImage {
  var bytes = [UInt8]()
  bytes.reserveCapacity(w * h * 4)
  for y in 0..<h {
    for x in 0..<w {
      let (r, g, b, a) = pixel(x, y)
      bytes.append(contentsOf: [r, g, b, a])
    }
  }
  let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
  return try #require(CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
    bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
}

private func rendered(_ image: CGImage, _ marks: [Mark]) throws -> Data {
  let flat = try #require(Flatten.image(image, marks: marks))
  return try #require(flat.dataProvider?.data) as Data
}

@Test func cleanPNGPreservesNativeP3AndDepthWithoutInvisibleRGB() async throws {
  let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
  for depth in [8, 16] {
    // An adversarial zero-alpha pixel, followed by an opaque color whose
    // low bits are observable after a 16-bit round trip.
    let input: [UInt8] = depth == 8
      ? [205, 215, 236, 0, 244, 117, 19, 255]
      : [231, 220, 23, 184, 19, 29, 0, 0, 138, 173, 129, 115, 201, 95, 255, 255]
    let provider = try #require(CGDataProvider(data: Data(input) as CFData))
    for alpha in [CGImageAlphaInfo.last, .premultipliedLast] {
      let flags = alpha.rawValue | (depth == 8 ? 0 : CGBitmapInfo.byteOrder16Little.rawValue)
      let source = try #require(CGImage(width: 2, height: 1, bitsPerComponent: depth,
        bitsPerPixel: depth * 4, bytesPerRow: input.count, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: flags), provider: provider, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent))
      let flat = try #require(Flatten.image(source, marks: []))
      let png = try await Flatten.png(source, marks: [])
      let file = try #require(CGImageSourceCreateWithData(png as CFData, nil))
      #expect(ExportRasterAudit.hasOnlyPrimaryImage(png, source: file))
      let decoded = try #require(CGImageSourceCreateImageAtIndex(file, 0, nil))
      for image in [flat, decoded] {
        #expect(image.width == 2 && image.height == 1)
        #expect(image.bitsPerComponent == depth && image.colorSpace == space)
        let bytes = try #require(image.dataProvider?.data) as Data
        let pixel = input.count / 2
        #expect(bytes.prefix(pixel).allSatisfy { $0 == 0 })
        #expect(bytes[pixel..<(2 * pixel)].elementsEqual(input.suffix(pixel)))
      }
    }
  }
}

@Test func safeMosaicUsesOneOuterRingAndAnOpaqueLowContrastTexture() throws {
  let size = CGSize(width: 137, height: 93)
  let mask = Mark(ink: .mosaic, points: [
    CGPoint(x: (104.0 + 1e-8) / 137, y: 58.0 / 93),
    CGPoint(x: (32.0 - 1e-8) / 137, y: 18.0 / 93),
  ], opacity: 20)
  let rect = CGRect(x: 31, y: 17, width: 74, height: 42)
  #expect(mask.coverage(in: size) == rect)
  for (r, g, b): (UInt8, UInt8, UInt8) in [(255, 255, 255), (30, 35, 45), (195, 231, 220)] {
    func source(secret: RGBA) throws -> CGImage {
      try raster(137, 93) { x, y in
        if (31..<105).contains(x) && (17..<59).contains(y) { return secret }
        // A narrow fringe of public dark text should not be stretched into the mask.
        if (30...105).contains(x) && (16...59).contains(y) && x > 35 { return (r, g, b, 255) }
        return (0, 0, 0, 255)
      }
    }
    let a = try source(secret: (255, 0, 0, 255))
    let bImage = try source(secret: (0, 0, 0, 0))
    let base = ImageTools.mosaicBackground(around: rect, in: a, canvas: size, excluding: [rect])
    #expect(base == ImageTools.MosaicColor(red: Int(r), green: Int(g), blue: Int(b)))
    let bytes = try rendered(a, [mask])
    #expect(try bytes == rendered(bImage, [mask]))
    var reds = Set<Int>()
    var opaque = true
    for y in 17..<59 {
      for x in 31..<105 {
        let i = 4 * (137 * y + x)
        reds.insert(Int(bytes[i]))
        opaque = opaque && bytes[i + 3] == 255
      }
    }
    #expect(opaque)
    #expect(reds.count >= 4)
    #expect(reds.allSatisfy { abs($0 - Int(r)) <= 24 })
    #expect(reds.max()! - reds.min()! <= 24)
  }
}

@Test func safeMosaicExcludesExpandedNeighborsAtCroppedEdgesInEitherOrder() throws {
  let size = CGSize(width: 101, height: 81)
  // A cropped mark extends past three edges. The only available ring is row 51.
  let first = Mark(ink: .mosaic, points: [CGPoint(x: -0.1, y: -0.2), CGPoint(x: 1.1, y: 50.0 / 81)])
  for ink in [Ink.redact, .mosaic] {
    for top in [36, 52] {
      // At y=52 the neighbor reaches the ring solely via its 1-pixel safety rim.
      let other = Mark(ink: ink, points: [
        CGPoint(x: 0, y: CGFloat(top) / 81), CGPoint(x: 54.0 / 101, y: 1),
      ])
      func source(_ secret: RGBA) throws -> CGImage {
        try raster(101, 81) { x, y in
          if y < 51 || x < 55 { return secret }
          if y == 51 { return (70, 114, 166, 255) }
          return (0, 0, 0, 0)
        }
      }
      let dark = try source((0, 0, 0, 255))
      let clear = try source((0, 0, 0, 0))
      for marks in [[first, other], [other, first]] {
        let base = ImageTools.mosaicBackground(around: first.coverage(in: size), in: dark, canvas: size,
                                               excluding: marks.map { $0.coverage(in: size) })
        #expect(base == ImageTools.MosaicColor(red: 70, green: 114, blue: 166))
        let flat = try rendered(dark, marks)
        #expect(try flat == rendered(clear, marks))
        #expect(flat[(79 * 101 + 97) * 4 + 3] == 0)
      }
    }
  }
}

@Test func safeMosaicHasNeutralFallbackAndNoDirectionalSampling() throws {
  let size = CGSize(width: 80, height: 56)
  let rect = CGRect(x: 10, y: 10, width: 60, height: 36)
  func color(_ source: CGImage?, covers: [CGRect] = []) -> ImageTools.MosaicColor {
    ImageTools.mosaicBackground(around: rect, in: source, canvas: size, excluding: covers + [rect])
  }
  let split = try raster(80, 56) { _, y in y < 28 ? (20, 46, 90, 255) : (80, 100, 210, 255) }
  #expect(color(split) == ImageTools.MosaicColor(red: 50, green: 73, blue: 150))
  #expect(color(split, covers: [CGRect(origin: .zero, size: size)]) == .fallback)
  #expect(try color(raster(80, 56) { _, _ in (9, 1, 1, 12) }) == .fallback)
  #expect(try color(raster(81, 56) { _, _ in (0, 0, 0, 255) }) == .fallback)
  #expect(color(nil) == .fallback)
}

@Test func polylinePaintsAllLegsAndBadgesStayBelowBothCovers() throws {
  let size = CGSize(width: 128, height: 128)
  let paper = try raster(128, 128) { _, _ in (255, 255, 255, 255) }
  let line = Mark(ink: .line, points: [
    CGPoint(x: 0.125, y: 0.125), CGPoint(x: 0.75, y: 0.125),
    CGPoint(x: 0.75, y: 0.875), CGPoint(x: 0.125, y: 0.875),
  ], pigment: .black)
  let result = try #require(Flatten.image(paper, marks: [line]))
  for point in [CGPoint(x: 56, y: 16), CGPoint(x: 96, y: 64), CGPoint(x: 56, y: 112)] {
    #expect(EditorColor.sample(result, at: point, in: size, marks: [])?.red == 0)
  }
  #expect(EditorColor.sample(result, at: CGPoint(x: 16, y: 64), in: size, marks: [])?.red == 255)

  let badge = Mark(ink: .number, points: [CGPoint(x: 0.5, y: 0.5)], caption: "1")
  let corners = [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.75)]
  let green = Mark(ink: .highlight, points: corners, pigment: .green, opacity: 100)
  let mosaic = Mark(ink: .mosaic, points: corners)
  let solid = Mark(ink: .redact, points: corners)
  let visible = try rendered(paper, [badge, green])
  #expect(try visible == rendered(paper, [green, badge]))
  #expect(try visible != rendered(paper, [green]))
  #expect(try rendered(paper, [mosaic, badge, green]) == rendered(paper, [mosaic]))
  #expect(try rendered(paper, [solid, mosaic, badge, green]) == rendered(paper, [solid]))
}

@MainActor @Test func editorMosaicDuplicatePreviewRetainsSourceAndMatchesFinalPixels() throws {
  let original = CGSize(width: 256, height: 128)
  let image = try raster(256, 128) { _, _ in (19, 44, 93, 255) }
  let mask = Mark(ink: .mosaic, points: [CGPoint(x: 0.08, y: 0.24), CGPoint(x: 0.4, y: 0.76)])
  let duplicate = Mark(ink: .mosaic, points: [CGPoint(x: 0.6, y: 0.24), CGPoint(x: 0.92, y: 0.76)])
  let flat = try #require(Flatten.image(image, marks: [mask, duplicate]))
  for divisor in [1, 2] {
    let w = 256 / divisor, h = 128 / divisor
    let view = EditorPointerSurface.Surface(frame: CGRect(x: 0, y: 0, width: w, height: h))
    for index in [0, 9] {
      view.overlay = EditorPointerSurface(pointer: EditorPointer(), original: original, marks: [mask],
        live: duplicate, selected: index, source: image, duplicating: true)
      let c = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
        bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
      view.draw(view.bounds)
      NSGraphicsContext.restoreGraphicsState()
      let overlay = try #require(c.makeImage())
      for x in [60, 196] {
        let point = CGPoint(x: x / divisor, y: 60 / divisor)
        let expected = EditorColor.sample(flat, at: point, in: view.bounds.size, marks: [])
        #expect(EditorColor.sample(overlay, at: point, in: view.bounds.size, marks: []) == expected)
        #expect(EditorColor.sample(image, at: point, in: view.bounds.size, marks: [mask, duplicate]) == expected)
      }
    }
  }
}
