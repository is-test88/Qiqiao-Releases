import AppKit
import ImageIO
import Testing

@testable import Qiqiao

private func sensitivePairImage(variant: Int) throws -> CGImage {
  let width = 1200
  let height = 520
  let rep = try #require(
    NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
  )
  NSGraphicsContext.saveGraphicsState()
  defer { NSGraphicsContext.restoreGraphicsState() }
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  NSColor.white.setFill()
  NSRect(x: 0, y: 0, width: width, height: height).fill()

  let titleAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.monospacedSystemFont(ofSize: 36, weight: .semibold),
    .foregroundColor: NSColor.black,
  ]
  NSString(string: "PUBLIC-HEADER-SAFE-123").draw(at: NSPoint(x: 60, y: 420), withAttributes: titleAttrs)

  // Fill the entire masked zone with sharply different high-contrast content per variant.
  let bg = variant == 0 ? NSColor.white : NSColor(calibratedRed: 0.05, green: 0.12, blue: 0.25, alpha: 1)
  bg.setFill()
  NSRect(x: 60, y: 80, width: 1080, height: 280).fill()
  let fg = variant == 0 ? NSColor.black : NSColor(calibratedRed: 1, green: 0.85, blue: 0.1, alpha: 1)
  let secretAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.monospacedSystemFont(ofSize: 34, weight: .bold),
    .foregroundColor: fg,
  ]
  let lines =
    variant == 0
    ? ["姓名：张三丰", "手机：13900001111", "邮箱：alpha@example.com", "密钥：sk-alpha1122334455667788"]
    : ["姓名：李四海", "手机：13899998888", "邮箱：omega@example.org", "密钥：sk-omega9988776655443322"]
  for (i, line) in lines.enumerated() {
    NSString(string: line).draw(at: NSPoint(x: 80, y: 290 - i * 62), withAttributes: secretAttrs)
  }
  return try #require(rep.cgImage)
}

@Test func safeMosaicAndRedactExportsAreByteIdenticalAcrossSecrets() async throws {
  let first = try sensitivePairImage(variant: 0)
  let second = try sensitivePairImage(variant: 1)
  // Top-left normalized coordinates covering NSRect(x: 60, y: 80, width: 1080, height: 280) on 1200x520.
  let secretPoints = [CGPoint(x: 56.0 / 1200, y: 156.0 / 520), CGPoint(x: 1144.0 / 1200, y: 444.0 / 520)]
  let forbidden = [
    "张三丰", "李四海",
    "13900001111", "13899998888",
    "alpha@example.com", "omega@example.org",
    "sk-alpha1122334455667788", "sk-omega9988776655443322",
  ]
  for ink in [Ink.mosaic, .redact] {
    let marks = [Mark(ink: ink, points: secretPoints)]
    for options in [ShelfImages(format: .png), ShelfImages(format: .jpeg, quality: 92)] {
      let a = try await EditorExport.encode(first, marks: marks, options: options)
      let b = try await EditorExport.encode(second, marks: marks, options: options)
      #expect(a == b)
      let audit = try EditorRedactionFinder.auditCleanExport(a, forbiddenSubstrings: forbidden)
      #expect(audit.passed)
      let src = try #require(CGImageSourceCreateWithData(a as CFData, nil))
      let img = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
      #expect(try ImageReading.words(img).contains("PUBLIC-HEADER-SAFE-123"))
    }
  }
}

@Test func safeMosaicPreventsSubpixelEdgeLeakageOnOddCanvas() throws {
  func canvas(gray: CGFloat) throws -> CGImage {
    let c = try #require(
      CGContext(
        data: nil, width: 333, height: 197, bitsPerComponent: 8, bytesPerRow: 333 * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    c.setFillColor(gray: 0.5, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: 333, height: 197))
    // Flip into top-left coordinates to match Mark.points so the entire secret sits inside the mosaic.
    c.translateBy(x: 0, y: 197)
    c.scaleBy(x: 1, y: -1)
    c.setFillColor(gray: gray, alpha: 1)
    c.fill(CGRect(x: 42, y: 47, width: 220, height: 86))
    return try #require(c.makeImage())
  }
  let mosaic = Mark(
    ink: .mosaic,
    points: [CGPoint(x: 0.1234, y: 0.2345), CGPoint(x: 0.7891, y: 0.6789)])
  let a = try #require(Flatten.image(try canvas(gray: 0), marks: [mosaic]))
  let b = try #require(Flatten.image(try canvas(gray: 1), marks: [mosaic]))
  let dataA = try #require(a.dataProvider?.data) as Data
  let dataB = try #require(b.dataProvider?.data) as Data
  #expect(dataA == dataB)
}

@Test func safeMosaicForcesOpaqueCoverageAndRespectsRedactOnTop() throws {
  let c = try #require(
    CGContext(
      data: nil, width: 200, height: 120, bitsPerComponent: 8, bytesPerRow: 800,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  c.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
  c.fill(CGRect(x: 0, y: 0, width: 200, height: 120))
  let source = try #require(c.makeImage())
  let label = Mark(ink: .label, points: [CGPoint(x: 0.1, y: 0.4)], pigment: .yellow, caption: "SECRET")
  let translucentMosaic = Mark(
    ink: .mosaic, points: [.zero, CGPoint(x: 1, y: 1)], opacity: 20)
  let topMask = Mark(
    ink: .redact, points: [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.75)])
  let marks = [translucentMosaic, topMask, label]
  let flat = try #require(Flatten.image(source, marks: marks))
  var history = MarkHistory()
  history.change { $0 = marks }
  #expect(history.captionCovered(label, size: CGSize(width: 200, height: 120)))
  let rep = NSBitmapImageRep(cgImage: flat)
  // Outside the top redaction, mosaic must be completely opaque neutral gray with no red/yellow bleed.
  let edge = try #require(rep.colorAt(x: 16, y: 16))
  #expect(edge.alphaComponent == 1)
  #expect(abs(edge.redComponent - edge.blueComponent) < 0.08)
  #expect(edge.redComponent < 0.9)
  // Compare against a completely blank source to prove zero bleed from the underlying label or red background.
  let alt = try #require(
    CGContext(
      data: nil, width: 200, height: 120, bitsPerComponent: 8, bytesPerRow: 800,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  alt.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
  alt.fill(CGRect(x: 0, y: 0, width: 200, height: 120))
  let altImage = try #require(alt.makeImage())
  let altFlat = try #require(Flatten.image(altImage, marks: [translucentMosaic, topMask]))
  let flatData = try #require(flat.dataProvider?.data) as Data
  let altData = try #require(altFlat.dataProvider?.data) as Data
  #expect(flatData == altData)
  // Solid redaction always remains pure black above mosaic.
  let center = try #require(rep.colorAt(x: 100, y: 60))
  #expect(center.redComponent == 0 && center.greenComponent == 0 && center.blueComponent == 0 && center.alphaComponent == 1)
}

@Test func redactionFinderCoversRetinaDescendersAndLeavesPublicHeader() async throws {
  let width = 1600
  let height = 700
  let rep = try #require(
    NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
  )
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  NSColor.white.setFill()
  NSRect(x: 0, y: 0, width: width, height: height).fill()
  let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.monospacedSystemFont(ofSize: 52, weight: .semibold),
    .foregroundColor: NSColor.black,
  ]
  NSString(string: "PUBLIC-DOC-TITLE").draw(at: NSPoint(x: 80, y: 560), withAttributes: attrs)
  NSString(string: "Phone: 13812345678").draw(at: NSPoint(x: 80, y: 400), withAttributes: attrs)
  NSString(string: "Email: gypq_user@example.com").draw(at: NSPoint(x: 80, y: 250), withAttributes: attrs)
  NSString(string: "Token: sk-gypq998877665544332211").draw(at: NSPoint(x: 80, y: 100), withAttributes: attrs)
  NSGraphicsContext.restoreGraphicsState()
  let image = try #require(rep.cgImage)
  let suggestions = try await EditorRedactionFinder.find(in: image)
  #expect(suggestions.count >= 3)
  let marks = suggestions.map { $0.asMark() }
  #expect(marks.allSatisfy { $0.ink == .redact })
  let png = try await EditorExport.encode(image, marks: marks, options: ShelfImages(format: .png))
  let forbidden = ["13812345678", "gypq_user@example.com", "sk-gypq998877665544332211"]
  let audit = try EditorRedactionFinder.auditCleanExport(png, forbiddenSubstrings: forbidden)
  #expect(audit.passed)
  let src = try #require(CGImageSourceCreateWithData(png as CFData, nil))
  let out = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
  #expect(try ImageReading.words(out).contains("PUBLIC-DOC-TITLE"))
}

@Test func safeMosaicAnchorsTilesAcrossBottomAndTopResize() throws {
  let c = try #require(
    CGContext(
      data: nil, width: 240, height: 240, bitsPerComponent: 8, bytesPerRow: 240 * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  c.setFillColor(gray: 0.9, alpha: 1)
  c.fill(CGRect(x: 0, y: 0, width: 240, height: 240))
  let source = try #require(c.makeImage())

  let base = Mark(ink: .mosaic, points: [CGPoint(x: 0.20, y: 0.25), CGPoint(x: 0.80, y: 0.55)])
  let grownBottom = Mark(ink: .mosaic, points: [CGPoint(x: 0.20, y: 0.25), CGPoint(x: 0.80, y: 0.85)])
  let grownTop = Mark(ink: .mosaic, points: [CGPoint(x: 0.20, y: 0.10), CGPoint(x: 0.80, y: 0.55)])

  let imgBase = try #require(Flatten.image(source, marks: [base]))
  let imgBottom = try #require(Flatten.image(source, marks: [grownBottom]))
  let imgTop = try #require(Flatten.image(source, marks: [grownTop]))

  let repBase = NSBitmapImageRep(cgImage: imgBase)
  let repBottom = NSBitmapImageRep(cgImage: imgBottom)
  let repTop = NSBitmapImageRep(cgImage: imgTop)

  for y in 72..<120 {
    for x in 60..<180 {
      let a = try #require(repBase.colorAt(x: x, y: y))
      let b = try #require(repBottom.colorAt(x: x, y: y))
      let t = try #require(repTop.colorAt(x: x, y: y))
      #expect(a == b)
      #expect(a == t)
    }
  }

  let samplePoint = CGPoint(x: 100.5, y: 95.5)
  let sampled = try #require(
    EditorColor.sample(source, at: samplePoint, in: CGSize(width: 240, height: 240), marks: [base]))
  let flattened = try #require(repBase.colorAt(x: 100, y: 95))
  #expect(sampled.red == Int((flattened.redComponent * 255).rounded()))
  #expect(sampled.green == Int((flattened.greenComponent * 255).rounded()))
  #expect(sampled.blue == Int((flattened.blueComponent * 255).rounded()))
  #expect(sampled.alpha == Int((flattened.alphaComponent * 255).rounded()))
}
