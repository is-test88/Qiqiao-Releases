import CoreText
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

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
  func draw(_ c: CGContext, size: CGSize, mosaic: CGImage? = nil) {
    let pts = points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
    guard let first = pts.first, let last = pts.last else { return }
    let rect = CGRect(
      x: min(first.x, last.x), y: min(first.y, last.y), width: abs(last.x - first.x),
      height: abs(last.y - first.y))
    let line = thickness(size)
    c.saveGState()
    defer { c.restoreGState() }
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
      c.clip(to: rect)
      if let mosaic {
        c.interpolationQuality = .high
        c.translateBy(x: 0, y: size.height)
        c.scaleBy(x: 1, y: -1)
        c.draw(mosaic, in: CGRect(origin: .zero, size: size))
      } else {
        c.setFillColor(gray: 0.4, alpha: 1)
        c.fill(rect)
      }
    case .redact:
      c.setShouldAntialias(false)
      c.setAlpha(1)
      c.fill(rect.integral.insetBy(dx: -1, dy: -1))
    case .box: c.stroke(rect)
    case .ellipse: c.strokeEllipse(in: rect)
    case .pen:
      c.addLines(between: pts)
      c.strokePath()
    case .line:
      c.move(to: first)
      c.addLine(to: last)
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
  private static func maskedCanvas(_ source: CGImage, masks: [Mark]) -> CGContext? {
    let w = source.width
    let h = source.height
    let size = CGSize(width: w, height: h)
    guard w > 0, h > 0, w <= 50_000_000 / h, let space = CGColorSpace(name: CGColorSpace.sRGB),
      let c = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    c.draw(source, in: CGRect(origin: .zero, size: size))
    c.translateBy(x: 0, y: size.height)
    c.scaleBy(x: 1, y: -1)
    for mark in masks { mark.draw(c, size: size) }
    return c
  }
  @concurrent static func preview(_ source: CGImage, masks: [Mark]) async -> CGImage? {
    if masks.isEmpty { return ImageTools.frostedGlass(source) }
    guard let masked = maskedCanvas(source, masks: masks)?.makeImage() else { return nil }
    return ImageTools.frostedGlass(masked)
  }
  static func image(_ source: CGImage, marks: [Mark]) -> CGImage? {
    let masks = marks.filter { $0.ink == .redact }
    let size = CGSize(width: source.width, height: source.height)
    guard let c = maskedCanvas(source, masks: masks) else { return nil }
    // Mask before downsampling as well as after compositing. Otherwise a mosaic
    // cell that straddles a redaction can carry color from inside it.
    var preview: CGImage?
    if marks.contains(where: { $0.ink == .mosaic }) {
      if masks.isEmpty {
        preview = ImageTools.frostedGlass(source)
      } else if let masked = c.makeImage() {
        preview = ImageTools.frostedGlass(masked)
      }
    }
    for mark in marks where mark.ink != .redact { mark.draw(c, size: size, mosaic: preview) }
    for mark in marks where mark.ink == .redact { mark.draw(c, size: size) }
    return c.makeImage()
  }
  @concurrent static func png(_ source: CGImage, marks: [Mark]) async throws -> Data {
    guard let flat = image(source, marks: marks) else { throw CocoaError(.fileWriteUnknown) }
    return try encodePNG(flat)
  }

  // A stitched image is already flat. Avoid allocating a second full-size canvas.
  nonisolated static func encodePNG(_ flat: CGImage) throws -> Data {
    let output = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(dest, flat, nil)
    guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    return output as Data
  }
}
