import CoreGraphics
import SwiftUI

struct EditorCanvasStyle: Equatable, Sendable {
  enum GradientPreset: String, CaseIterable, Sendable {
    case sunrise = "晨曦"
    case sky = "晴空"
    case mint = "薄荷"
    case graphite = "石墨"
    case paper = "纯白"
    case clear = "透明"

    var colors: (CGColor, CGColor)? {
      switch self {
      case .sunrise:
        (CGColor(srgbRed: 0.99, green: 0.78, blue: 0.62, alpha: 1),
         CGColor(srgbRed: 0.94, green: 0.56, blue: 0.48, alpha: 1))
      case .sky:
        (CGColor(srgbRed: 0.68, green: 0.85, blue: 0.99, alpha: 1),
         CGColor(srgbRed: 0.43, green: 0.57, blue: 0.96, alpha: 1))
      case .mint:
        (CGColor(srgbRed: 0.76, green: 0.95, blue: 0.87, alpha: 1),
         CGColor(srgbRed: 0.34, green: 0.78, blue: 0.72, alpha: 1))
      case .graphite:
        (CGColor(srgbRed: 0.24, green: 0.27, blue: 0.32, alpha: 1),
         CGColor(srgbRed: 0.13, green: 0.15, blue: 0.19, alpha: 1))
      case .paper:
        (CGColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 1),
         CGColor(srgbRed: 0.94, green: 0.95, blue: 0.97, alpha: 1))
      case .clear:
        nil
      }
    }
  }

  enum AspectPreset: String, CaseIterable, Sendable {
    case auto = "自动"
    case widescreen = "16:9"
    case classic = "4:3"
    case square = "1:1"
    case portrait = "4:5"

    var ratio: CGFloat? {
      switch self {
      case .auto: nil
      case .widescreen: 16.0 / 9.0
      case .classic: 4.0 / 3.0
      case .square: 1.0
      case .portrait: 4.0 / 5.0
      }
    }
  }

  var enabled: Bool = false
  var padding: Int = 48
  var cornerRadius: CGFloat = 14
  var shadowRadius: CGFloat = 24
  var gradient: GradientPreset = .sunrise
  var aspect: AspectPreset = .auto

  static let paddingOptions = [0, 24, 48, 72, 96]
  static let radiusOptions: [CGFloat] = [0, 8, 14, 20, 28]
  static let shadowOptions: [CGFloat] = [0, 12, 24, 36]

  func outputSize(for source: CGSize) -> CGSize {
    guard enabled, source.width > 0, source.height > 0 else { return source }
    let pad = CGFloat(max(0, padding)) * 2
    var width = ceil(source.width + pad)
    var height = ceil(source.height + pad)
    if let ratio = aspect.ratio {
      let current = width / height
      if current < ratio {
        width = ceil(height * ratio)
      } else if current > ratio {
        height = ceil(width / ratio)
      }
    }
    return CGSize(width: width, height: height)
  }

  func render(_ source: CGImage) -> CGImage? {
    guard enabled else { return source }
    let srcSize = CGSize(width: source.width, height: source.height)
    let outSize = outputSize(for: srcSize)
    let w = Int(outSize.width)
    let h = Int(outSize.height)
    guard w > 0, h > 0, w <= 50_000_000 / h,
      let space = CGColorSpace(name: CGColorSpace.sRGB),
      let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }

    let full = CGRect(origin: .zero, size: outSize)
    if let (start, end) = gradient.colors,
      let cgGradient = CGGradient(colorsSpace: space, colors: [start, end] as CFArray, locations: [0, 1])
    {
      ctx.drawLinearGradient(
        cgGradient,
        start: CGPoint(x: 0, y: outSize.height),
        end: CGPoint(x: outSize.width, y: 0),
        options: []
      )
    } else {
      ctx.clear(full)
    }

    let drawRect = CGRect(
      x: floor((outSize.width - srcSize.width) / 2),
      y: floor((outSize.height - srcSize.height) / 2),
      width: srcSize.width,
      height: srcSize.height
    )
    let clampedRadius = min(max(0, cornerRadius), min(drawRect.width, drawRect.height) / 2)
    let roundedPath = CGPath(
      roundedRect: drawRect, cornerWidth: clampedRadius, cornerHeight: clampedRadius, transform: nil)

    if shadowRadius > 0 {
      ctx.saveGState()
      ctx.setShadow(
        offset: CGSize(width: 0, height: -max(4, shadowRadius * 0.35)),
        blur: shadowRadius,
        color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.28)
      )
      ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
      ctx.addPath(roundedPath)
      ctx.fillPath()
      ctx.restoreGState()
    }

    ctx.saveGState()
    ctx.addPath(roundedPath)
    ctx.clip()
    ctx.draw(source, in: drawRect)
    ctx.restoreGState()

    return ctx.makeImage()
  }
}

/// Pixel-accurate ruler measurement computed in original image pixel coordinates,
/// independent of display backing scale factor (1x/2x/3x) or editor viewport zoom.
struct EditorRulerMeasurement: Equatable, Sendable {
  let startUnit: CGPoint
  let endUnit: CGPoint
  let imageSize: CGSize

  var startPixel: CGPoint {
    CGPoint(
      x: (startUnit.x * imageSize.width).rounded(),
      y: (startUnit.y * imageSize.height).rounded()
    )
  }

  var endPixel: CGPoint {
    CGPoint(
      x: (endUnit.x * imageSize.width).rounded(),
      y: (endUnit.y * imageSize.height).rounded()
    )
  }

  var deltaX: Int { Int(abs(endPixel.x - startPixel.x).rounded()) }
  var deltaY: Int { Int(abs(endPixel.y - startPixel.y).rounded()) }
  var distance: Int { Int(hypot(Double(deltaX), Double(deltaY)).rounded()) }

  var label: String {
    if deltaX == 0 || deltaY == 0 {
      return "\(max(deltaX, deltaY)) px"
    }
    return "宽 \(deltaX) × 高 \(deltaY) px · 斜距 \(distance) px"
  }
}
