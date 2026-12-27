import CoreText
import SwiftUI

enum Ink: String, CaseIterable, Sendable {
  case redact = "实色遮挡"
  case mosaic = "马赛克"
  case box = "矩形"
  case ellipse = "椭圆"
  case arrow = "箭头"
  case pen = "画笔"
  case line = "直线"
  case highlight = "高亮"
  case number = "编号"
  case label = "文字"

  var isCover: Bool { self == .mosaic || self == .redact }
}
enum Pigment: String, CaseIterable, Sendable, Codable {
  case red = "红"
  case blue = "蓝"
  case green = "绿"
  case yellow = "黄"
  case black = "黑", white = "白"
  var color: CGColor {
    switch self {
    case .black: CGColor(gray: 0, alpha: 1)
    case .white: CGColor(gray: 1, alpha: 1)
    case .red: CGColor(red: 1, green: 0.22, blue: 0.06, alpha: 1)
    case .blue: CGColor(red: 0.07, green: 0.35, blue: 0.95, alpha: 1)
    case .green: CGColor(red: 0, green: 0.62, blue: 0.36, alpha: 1)
    case .yellow: CGColor(red: 1, green: 0.84, blue: 0, alpha: 1)
    }
  }
}
struct Mark: Sendable, Equatable {
  let ink: Ink
  var points: [CGPoint]
  var pigment: Pigment = .red
  var weight: CGFloat = 1
  var caption = ""
  var opacity: Int? = nil
  var strokeReference: CGFloat? = nil
  // The shadow padding is outside the selected image. Cropped portions of
  // a label, line or mask must never become visible there, even after undo.
  var contentClip: CGRect?
  init(ink: Ink, points: [CGPoint], pigment: Pigment? = nil, weight: CGFloat = 1,
       caption: String = "", opacity: Int? = nil, strokeReference: CGFloat? = nil) {
    self.ink = ink
    self.points = points
    self.pigment = pigment ?? (ink == .redact ? .black : .red)
    self.weight = weight
    self.caption = caption
    self.opacity = opacity
    self.strokeReference = strokeReference
  }
  static func nextNumber(_ marks: [Mark]) -> String {
    String(marks.lazy.filter { $0.ink == .number }.count + 1)
  }
  // Maps the two corners to the exact pixels used both for exclusion and for paint.
  // A crop followed by expansion may leave an integral edge a few ulps off.
  func coverage(in size: CGSize) -> CGRect {
    guard let a = points.first, let b = points.last else { return .null }
    func snapped(_ v: CGFloat) -> CGFloat {
      abs(v - v.rounded()) <= 1e-7 ? v.rounded() : v
    }
    let left = floor(snapped(min(a.x, b.x) * size.width)) - 1
    let top = floor(snapped(min(a.y, b.y) * size.height)) - 1
    let right = ceil(snapped(max(a.x, b.x) * size.width)) + 1
    let bottom = ceil(snapped(max(a.y, b.y) * size.height)) + 1
    let coverage = CGRect(x: left, y: top, width: right - left, height: bottom - top)
    return contentClip?.intersection(coverage) ?? coverage
  }

  // Preview, eyedropper and export share the same layer order. Use only the
  // original, unscaled crop for the background, never the painted viewport.
  static func drawAnnotations(_ marks: [Mark], in c: CGContext, size: CGSize, source: CGImage? = nil) {
    Flatten.composite(marks, in: c, size: size, source: source)
  }
  static func arrowPath(from first: CGPoint, to last: CGPoint, line: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let dx = last.x - first.x
    let dy = last.y - first.y
    let length = hypot(dx, dy)
    guard length > 0, line > 0 else { return path }
    // One filled silhouette keeps the tip exact and avoids a darker seam
    // under translucent ink. Short arrows always leave room for the shaft.
    // Above the normal 2 px stroke, grow more slowly on large canvases.
    let head = min(length * 0.42, line * 14, 20 + line * 4)
    let wing = head * 0.66
    let neck = head * 0.24
    let ux = dx / length
    let uy = dy / length
    func base(_ offset: CGFloat) -> CGPoint {
      CGPoint(x: last.x - ux * head - uy * offset, y: last.y - uy * head + ux * offset)
    }
    path.move(to: first)
    path.addLine(to: base(neck))
    path.addLine(to: base(wing))
    path.addLine(to: last)
    path.addLine(to: base(-wing))
    path.addLine(to: base(-neck))
    path.closeSubpath()
    return path
  }
  fileprivate func draw(_ c: CGContext, size: CGSize, background: ImageTools.MosaicColor = .fallback) {
    let pts = points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
    guard let first = pts.first, let last = pts.last else { return }
    let rect = CGRect(
      x: min(first.x, last.x), y: min(first.y, last.y), width: abs(last.x - first.x),
      height: abs(last.y - first.y))
    let line = thickness(size)
    c.saveGState()
    defer { c.restoreGState() }
    if let contentClip {
      guard !contentClip.isEmpty else { return }
      c.clip(to: contentClip)
    }
    // A numbered badge and its text must fade as one composited mark.
    let percent = ink.allowsStyle ? style.percent : 100
    c.setAlpha(CGFloat(percent) / 100)
    let grouped = ink == .number && percent < 100
    if grouped { c.beginTransparencyLayer(auxiliaryInfo: nil) }
    defer { if grouped { c.endTransparencyLayer() } }
    c.setStrokeColor(pigment.color)
    c.setFillColor(pigment.color)
    c.setLineCap(.round)
    c.setLineJoin(.round)
    c.setLineWidth(line)
    switch ink {
    case .mosaic:
      let covered = coverage(in: size)
      guard !covered.isEmpty else { return }
      c.setShouldAntialias(false)
      c.setAlpha(1)
      c.setBlendMode(.copy)
      c.clip(to: covered)
      c.setFillColor(background.color)
      c.fill(covered)
      // The base covers the full mask. Generate texture only for this
      // strip, still aligned to the original canvas's global tile grid.
      let visible = covered.intersection(c.boundingBoxOfClipPath)
      if let grid = ImageTools.safeMosaicGrid(covering: visible, canvas: size, background: background) {
        // Even the texture is fully opaque by the time it reaches the canvas.
        c.interpolationQuality = .none
        c.draw(grid.image, in: grid.rect)
      }
    case .redact:
      let covered = coverage(in: size)
      guard !covered.isEmpty else { return }
      c.setShouldAntialias(false)
      c.setAlpha(1)
      c.setBlendMode(.copy)
      c.fill(covered)
    case .box: c.stroke(rect)
    case .ellipse: c.strokeEllipse(in: rect)
    case .line, .pen:
      c.addLines(between: pts)
      c.strokePath()
    case .highlight:
      c.fill(rect)
    case .number, .label:
      guard !caption.isEmpty else { return }
      let badge = ink == .number
      let font = CTFontCreateWithName("Helvetica-Bold" as CFString, line * 7, nil)
      let textColor = badge ? CGColor(gray: pigment == .yellow || pigment == .white ? 0 : 1, alpha: 1) : pigment.color
      let text = NSAttributedString(
        string: caption,
        attributes: [
          NSAttributedString.Key(kCTFontAttributeName as String): font,
          NSAttributedString.Key(kCTForegroundColorAttributeName as String): textColor,
        ])
      let label = CTLineCreateWithAttributedString(text)
      var ascent: CGFloat = 0
      var descent: CGFloat = 0
      let width = CGFloat(CTLineGetTypographicBounds(label, &ascent, &descent, nil))
      if badge {
        let radius = max(6 * line, width / 2 + line)
        c.fillEllipse(
          in: CGRect(x: last.x - radius, y: last.y - radius, width: radius * 2, height: radius * 2))
      }
      c.translateBy(
        x: badge ? last.x - width / 2 : last.x,
        y: badge ? last.y + (ascent - descent) / 2 : last.y + ascent)
      c.scaleBy(x: 1, y: -1)
      c.textMatrix = .identity
      c.textPosition = .zero
      CTLineDraw(label, c)
    case .arrow:
      c.addPath(Self.arrowPath(from: first, to: last, line: line))
      c.fillPath()
    }
  }
}
enum Flatten {
  fileprivate static func composite(_ marks: [Mark], in c: CGContext, size: CGSize, source: CGImage?,
                                    backgrounds: [CGRect: ImageTools.MosaicColor] = [:]) {
    for mark in marks where !mark.ink.isCover && mark.ink != .number { mark.draw(c, size: size) }
    for mark in marks where mark.ink == .number { mark.draw(c, size: size) }
    if marks.contains(where: { $0.ink == .mosaic }) {
      let excluded = marks.compactMap { $0.ink.isCover ? $0.coverage(in: size) : nil }
      for mark in marks where mark.ink == .mosaic {
        let rect = mark.coverage(in: size)
        guard c.boundingBoxOfClipPath.intersects(rect) else { continue }
        let base = backgrounds[rect] ?? ImageTools.mosaicBackground(
          around: rect, in: source, canvas: size, excluding: excluded)
        mark.draw(c, size: size, background: base)
      }
    }
    for mark in marks where mark.ink == .redact { mark.draw(c, size: size) }
  }

  // Fresh bitmap only. Preserve standard RGB profiles for untouched captures,
  // never copy a custom profile (it can contain private descriptions).
  static func exportSpace(_ source: CGImage, annotated: Bool) -> CGColorSpace? {
    if !annotated, let profile = source.colorSpace, profile.model == .rgb {
      if let name = profile.name, let standard = CGColorSpace(name: name) { return standard }
      if profile.isWideGamutRGB { return CGColorSpace(name: CGColorSpace.displayP3) }
    }
    return CGColorSpace(name: CGColorSpace.sRGB)
  }

  // Both callers provide tightly packed premultiplied RGBA contexts. A
  // same-format Quartz copy can retain invalid RGB in fully transparent
  // premultiplied input. Clear it before blending any annotation over it.
  static func drawSource(_ source: CGImage, in c: CGContext) {
    c.interpolationQuality = .none
    c.setBlendMode(.copy)
    c.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
    c.setBlendMode(.normal)
    guard source.alphaInfo == .premultipliedFirst || source.alphaInfo == .premultipliedLast,
      let buffer = c.data else { return }
    func clear<T: FixedWidthInteger & UnsignedInteger>(_ pixels: UnsafeMutablePointer<T>) {
      let alpha = (T.max << (T.bitWidth * 3 / 4)).littleEndian
      for i in 0..<(c.width * c.height) where pixels[i] & alpha == 0 { pixels[i] = 0 }
    }
    if c.bitsPerComponent == 16 {
      clear(buffer.assumingMemoryBound(to: UInt64.self))
    } else {
      clear(buffer.assumingMemoryBound(to: UInt32.self))
    }
  }

  static func image(_ source: CGImage, marks: [Mark]) -> CGImage? {
    let w = source.width
    let h = source.height
    let high = marks.isEmpty && source.bitsPerComponent > 8
    let order = high ? CGBitmapInfo.byteOrder16Little : .byteOrder32Big
    guard w > 0, h > 0, w <= 50_000_000 / h, let space = exportSpace(source, annotated: !marks.isEmpty),
      let c = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: high ? 16 : 8, bytesPerRow: w * (high ? 8 : 4),
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | order.rawValue)
    else { return nil }
    if marks.isEmpty {
      drawSource(source, in: c)
    } else {
      guard let dest = c.data else { return nil }
      do {
        try renderStrips(source, marks: marks, space: space) { first, bytes in
          dest.advanced(by: first * w * 4).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }
      } catch { return nil }
    }
    return c.makeImage()
  }

  // Quartz computes edge coverage after clipping. Use the very same strip
  // origins for OCR, styled output and direct delivery. The extra rows put
  // the visible seams inside the raster, never on a clipping boundary.
  static func renderStrips(_ source: CGImage, marks: [Mark], space: CGColorSpace, depth: Int = 8,
                           consume: (Int, UnsafeRawBufferPointer) throws -> Void) throws {
    let w = source.width, h = source.height
    guard depth == 8 || (depth == 16 && marks.isEmpty) else { throw CocoaError(.fileWriteUnknown) }
    let rowBytes = w * (depth / 2)
    let order = depth == 16 ? CGBitmapInfo.byteOrder16Little : .byteOrder32Big
    let size = CGSize(width: w, height: h)
    let covers = marks.compactMap { $0.ink.isCover ? $0.coverage(in: size) : nil }
    var colors = [CGRect: ImageTools.MosaicColor]()
    for mask in marks where mask.ink == .mosaic {
      try Task.checkCancellation()
      let rect = mask.coverage(in: size)
      colors[rect] = ImageTools.mosaicBackground(around: rect, in: source, canvas: size, excluding: covers)
    }
    let step = max(1, min(256, 1_048_576 / rowBytes))
    let bleed = marks.isEmpty ? 0 : min(4, step / 4)
    for first in stride(from: 0, to: h, by: step) {
      try Task.checkCancellation()
      try autoreleasepool {
        let start = max(0, first - bleed)
        let count = min(step, h - first)
        let rows = min(first + count + bleed, h) - start
        guard let strip = source.cropping(to: CGRect(x: 0, y: start, width: w, height: rows)),
          let c = CGContext(data: nil, width: w, height: rows, bitsPerComponent: depth, bytesPerRow: rowBytes,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | order.rawValue),
          let buffer = c.data else { throw CocoaError(.fileWriteUnknown) }
        drawSource(strip, in: c)
        if !marks.isEmpty {
          c.translateBy(x: 0, y: CGFloat(start + rows))
          c.scaleBy(x: 1, y: -1)
          // The final pass also hides any later annotation crossing a mask.
          for mask in marks where mask.ink == .redact { mask.draw(c, size: size) }
          composite(marks, in: c, size: size, source: source, backgrounds: colors)
        }
        try withExtendedLifetime(c) {
          let bytes = buffer.advanced(by: (first - start) * rowBytes)
          try consume(first, UnsafeRawBufferPointer(start: bytes, count: count * rowBytes))
        }
      }
    }
  }
}
