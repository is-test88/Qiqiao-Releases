import CoreGraphics
import Foundation

enum ShotShadow {
  static let margin = 40

  static func canvas(width: Int, height: Int) throws -> (width: Int, height: Int) {
    let limit = 50_000_000
    guard width > 0, height > 0, width <= limit / height else { throw ShotError.size }
    let w = width + margin * 2
    let h = height + margin * 2
    guard w <= limit / h else { throw ShotError.size }
    return (w, h)
  }

  @concurrent static func render(_ image: CGImage, rectangular: Bool = false) async throws -> CGImage {
    try Task.checkCancellation()
    let size = try canvas(width: image.width, height: image.height)
    let source = image.colorSpace
    let space = source?.model == .rgb ? source : CGColorSpace(name: CGColorSpace.sRGB)
    let highDepth = image.bitsPerComponent > 8
    var flags = CGImageAlphaInfo.premultipliedLast.rawValue
    if highDepth {
      flags |= CGBitmapInfo.byteOrder16Little.rawValue
      if image.bitmapInfo.contains(.floatComponents) {
        flags |= CGBitmapInfo.floatComponents.rawValue
      }
    }
    guard let space,
      let context = CGContext(
        data: nil, width: size.width, height: size.height,
        bitsPerComponent: highDepth ? 16 : 8, bytesPerRow: 0, space: space, bitmapInfo: flags)
    else { throw CocoaError(.coderInvalidValue) }
    let frame = CGRect(x: margin, y: margin, width: image.width, height: image.height)
    context.clear(CGRect(x: 0, y: 0, width: size.width, height: size.height))
    context.interpolationQuality = .none
    context.saveGState()
    context.setShadow(
      offset: CGSize(width: 0, height: -6), blur: 18,
      color: CGColor(gray: 0, alpha: 0.30))
    // An editable region may receive a mask later. Casting its shadow from the
    // original alpha would reproduce hidden silhouettes outside the mask.
    if rectangular {
      context.setFillColor(gray: 0, alpha: 1)
      context.fill(frame)
    } else {
      context.draw(image, in: frame)
    }
    context.restoreGState()
    try Task.checkCancellation()
    // Keep the shadow outside the source rectangle. Source-over would
    // darken semitransparent pixels and fill transparent holes.
    context.setBlendMode(.copy)
    context.draw(image, in: frame)
    guard let output = context.makeImage() else { throw CocoaError(.coderInvalidValue) }
    try Task.checkCancellation()
    return output
  }
}
