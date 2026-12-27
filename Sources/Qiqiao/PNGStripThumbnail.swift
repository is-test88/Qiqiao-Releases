import CoreGraphics
import Foundation

/// Downsize upright 8-bit captures to sRGB in one verified pass. ImageIO's PNG
/// thumbnail decoder can retain a full-width strip after each conversion.
enum PNGStripThumbnail {
  static func image(_ input: ShelfImageInput, edge: Int) throws -> CGImage? {
    guard (1...50_000).contains(edge), let source = try PNGStripSource(input) else { return nil }
    return try image(source, edge: edge, name: input.url.lastPathComponent, transparent: false)
  }

  // The shelf's review must keep alpha and the original color space. Lossy
  // delivery instead composites onto white and produces compact sRGB.
  static func image(_ source: PNGStripSource, edge: Int, name: String, transparent: Bool) throws -> CGImage? {
    guard edge > 0, let size = transparent ? previewSize(source, edge: edge) : dimensions(source, edge: edge)
    else { return nil }
    // A four-channel bitmap can require a second surface during HEIC
    // encoding. Only the live review needs premultiplied RGBA.
    guard let space = CGColorSpace(name: transparent ? source.previewProfile.name : CGColorSpace.sRGB)
    else { throw ShelfImages.Failure.encoding(name) }
    do {
      if transparent {
        return try source.preview(width: size.width, height: size.height, alpha: .premultipliedLast, space: space) {
          try rows(source, width: size.width, height: size.height, transparent: true,
                   profile: source.previewProfile, emit: $0)
        }
      }
      return try LargeImageBuffer.rgb(width: size.width, height: size.height, alpha: .none, space: space) {
        pixels, stride in
        var line = 0
        try rows(source, width: size.width, height: size.height, transparent: false, profile: .sRGB) { row in
          (pixels + line * stride).copyMemory(from: row.baseAddress!, byteCount: row.count)
          line += 1
        }
      }
    } catch PNGStripSource.Failure.unsupported {
      return nil
    } catch PNGStripSource.Failure.corrupt {
      throw ShelfImages.Failure.input(name)
    } catch is CocoaError {
      throw ShelfImages.Failure.encoding(name)
    }
  }

  static func previewSize(_ source: PNGStripSource, edge: Int) -> (width: Int, height: Int) {
    if edge > 0, let scaled = dimensions(source, edge: edge) { return scaled }
    let factor = min(1, Double(max(1, edge)) / Double(max(source.width, source.height)))
    return (max(1, Int(Double(source.width) * factor)), max(1, Int(Double(source.height) * factor)))
  }

  // Match the existing ImageIO thumbnail dimensions. It computes the scale
  // from a power-of-two subsample, then rounds the short edge to even. Use
  // the original pixels for coverage, including the last odd row or column.
  static func dimensions(_ source: PNGStripSource, edge: Int) -> (width: Int, height: Int)? {
    var longest = max(source.width, source.height)
    guard edge < longest else { return nil }
    var shortest = min(source.width, source.height)
    for _ in 0..<5 {
      guard longest > 2 * edge else { break }
      longest /= 2
      shortest /= 2
    }
    guard shortest > 0 else { return nil }
    let scale = Double(Float(edge) / Float(longest))
    let shortEdge = max(1, Int((Double(shortest) * scale).rounded(.toNearestOrEven)))
    return source.width >= source.height ? (edge, shortEdge) : (shortEdge, edge)
  }

  // A full-screen 2× review can show over ten million source pixels at
  // once. Resample just that viewport, including the partial edge pixels.
  static func section(_ source: PNGStripSource, in rect: CGRect, limit: Int) throws -> CGImage {
    guard limit > 0, rect == rect.integral, rect.width > 0, rect.height > 0,
      CGRect(x: 0, y: 0, width: source.width, height: source.height).contains(rect),
      let space = CGColorSpace(name: source.previewProfile.name) else { throw ShelfImages.Failure.sourceChanged }
    let factor = min(1, sqrt(CGFloat(limit) / (rect.width * rect.height)))
    let width = min(limit, max(1, Int(rect.width * factor)))
    let height = min(limit / width, max(1, Int(rect.height * factor)))
    return try source.preview(width: width, height: height, alpha: .premultipliedLast, space: space) {
      try rows(source, width: width, height: height, transparent: true,
               profile: source.previewProfile, crop: rect, emit: $0)
    }
  }

  // Integer area filter. In units of 1 / outputWidth a source pixel spans
  // outputWidth ticks and a destination pixel spans sourceWidth ticks. Each
  // input overlaps at most two destinations per axis, so one accumulated
  // target row suffices. The 50 MP input limit bounds each sum to 255 * 50M.
  static func rows(_ source: PNGStripSource, width: Int, height: Int, transparent: Bool,
    profile: PNGScanlines.Profile, crop: CGRect? = nil, emit: (UnsafeRawBufferPointer) throws -> Void) throws {
    typealias RGBA = SIMD4<Int>
    let channels = transparent ? 4 : 3
    let inputWidth = crop.map { Int($0.width) } ?? source.width
    let inputHeight = crop.map { Int($0.height) } ?? source.height
    let x0 = Int(crop?.minX ?? 0), y0 = Int(crop?.minY ?? 0)
    let area = inputWidth * inputHeight
    guard width > 0, width <= inputWidth, height > 0, height <= inputHeight,
      x0 >= 0, x0 <= source.width - inputWidth, y0 >= 0, y0 <= source.height - inputHeight
    else { throw PNGStripSource.Failure.unsupported }
    let output = UnsafeMutablePointer<UInt8>.allocate(capacity: channels * width)
    defer { output.deallocate() }
    var line = 0
    var sums = [RGBA](repeating: .zero, count: width)
    var remainingY = inputHeight, outputY = 0
    try source.readRows(convertedTo: profile) { row in
      defer { line += 1 }
      guard line >= y0, line < y0 + inputHeight else { return }
      let bytes = row.baseAddress!.assumingMemoryBound(to: UInt8.self) + 4 * x0
      let yWeight = min(remainingY, height)
      let finishesRow = yWeight == remainingY
      var remainingX = inputWidth, outputX = 0
      var horizontal = RGBA.zero
      for x in 0..<inputWidth {
        let p = bytes + 4 * x
        let alpha = p[3]
        let color: RGBA
        if alpha == 255 {
          color = RGBA(Int(p[0]), Int(p[1]), Int(p[2]), 255)
        } else {
          let a = Int(alpha), background = transparent ? 0 : 255 - a
          color = RGBA(background + (Int(p[0]) * a + 127) / 255,
                       background + (Int(p[1]) * a + 127) / 255,
                       background + (Int(p[2]) * a + 127) / 255, a)
        }
        let xWeight = min(remainingX, width)
        horizontal &+= color &* xWeight
        remainingX -= xWeight
        guard remainingX == 0 else { continue }
        let total = sums[outputX] &+ horizontal &* yWeight
        if finishesRow {
          let dest = output + channels * outputX
          dest[0] = UInt8((total.x + area / 2) / area)
          dest[1] = UInt8((total.y + area / 2) / area)
          dest[2] = UInt8((total.z + area / 2) / area)
          if transparent { dest[3] = UInt8((total.w + area / 2) / area) }
          sums[outputX] = horizontal &* (height - yWeight)
        } else {
          sums[outputX] = total
        }
        outputX += 1
        horizontal = color &* (width - xWeight)
        remainingX = inputWidth - (width - xWeight)
      }
      if finishesRow {
        guard outputX == width, outputY < height else { throw PNGStripSource.Failure.corrupt }
        try emit(UnsafeRawBufferPointer(start: output, count: channels * width))
        outputY += 1
        remainingY = inputHeight - (height - yWeight)
      } else {
        remainingY -= yWeight
      }
    }
    guard outputY == height else { throw PNGStripSource.Failure.corrupt }
  }
}
