import Accelerate
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum ImageTools {
  @concurrent static func decode(data: Data) async throws -> CGImage {
    guard data.count <= 128 * 1024 * 1024,
      let source = CGImageSourceCreateWithData(data as CFData, nil),
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let w = props[kCGImagePropertyPixelWidth] as? Int,
      let h = props[kCGImagePropertyPixelHeight] as? Int,
      w > 0, h > 0, w <= 50_000_000 / h,
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceThumbnailMaxPixelSize: max(w, h),
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceCreateThumbnailFromImageAlways: true,
        ] as CFDictionary)
    else { throw CocoaError(.fileReadCorruptFile) }
    return image
  }
  @concurrent static func load(_ file: URL) async throws -> CGImage {
    guard file.isFileURL, let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
      bytes <= 128 * 1024 * 1024
    else { throw CocoaError(.fileReadTooLarge) }
    return try await decode(data: Data(contentsOf: file, options: .mappedIfSafe))
  }
  static func frostedGlass(_ image: CGImage) -> CGImage? {
    let w = max(1, image.width / 8)
    let h = max(1, image.height / 8)
    guard
      let c = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    c.setFillColor(gray: 1, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    c.interpolationQuality = .high
    c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    // Filter a small opaque surface. No original text can bleed through alpha.
    guard let pixels = c.data else { return nil }
    let scratch = UnsafeMutableRawPointer.allocate(byteCount: c.bytesPerRow * h, alignment: 64)
    defer { scratch.deallocate() }
    var src = vImage_Buffer(data: pixels, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: c.bytesPerRow)
    var dst = vImage_Buffer(data: scratch, height: src.height, width: src.width, rowBytes: src.rowBytes)
    for _ in 0..<4 {
      guard vImageBoxConvolve_ARGB8888(&src, &dst, nil, 0, 0, 3, 3, nil, vImage_Flags(kvImageEdgeExtend)) == kvImageNoError
      else { return nil }
      swap(&src, &dst)
    }
    c.setFillColor(gray: 1, alpha: 0.12)
    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    return c.makeImage()
  }
}
