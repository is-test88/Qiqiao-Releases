import CoreGraphics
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
  private static let safeMosaicPalette: [(UInt8, UInt8, UInt8)] = [
    (116, 122, 130),
    (130, 136, 144),
    (144, 150, 158),
    (158, 164, 172),
    (172, 178, 186),
    (186, 192, 200),
    (198, 204, 212),
    (212, 218, 224),
  ]

  static func safeMosaicTileSize(for size: CGSize) -> Int {
    let basis = min(size.width, size.height)
    guard basis.isFinite, basis > 0 else { return 12 }
    return max(8, min(16, Int((basis / 48).rounded())))
  }

  static func safeMosaicTileColor(col: Int, row: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
    var z = UInt64(bitPattern: Int64(col)) &* 0x9E37_79B9_7F4A_7C15
    z ^= UInt64(bitPattern: Int64(row)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    z ^= z >> 31
    let rgb = safeMosaicPalette[Int(z % UInt64(safeMosaicPalette.count))]
    return (rgb.0, rgb.1, rgb.2)
  }

  /// Generates an opaque mosaic grid strictly from tile coordinates.
  /// Never reads or averages source pixels, so masked content has zero mutual information.
  static func safeMosaicGrid(covering rect: CGRect, canvas size: CGSize) -> (image: CGImage, rect: CGRect)? {
    guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
    let clipped = rect.intersection(CGRect(origin: .zero, size: size))
    guard !clipped.isEmpty else { return nil }
    let tile = safeMosaicTileSize(for: size)
    let tileF = CGFloat(tile)
    let minCol = max(0, Int(floor(clipped.minX / tileF)))
    let maxCol = max(minCol, Int(ceil(clipped.maxX / tileF)) - 1)
    let minRow = max(0, Int(floor(clipped.minY / tileF)))
    let maxRow = max(minRow, Int(ceil(clipped.maxY / tileF)) - 1)
    let cols = maxCol - minCol + 1
    let rows = maxRow - minRow + 1
    guard cols > 0, rows > 0, cols <= 50_000_000 / rows else { return nil }
    var pixels = [UInt8](repeating: 255, count: cols * rows * 4)
    for r in 0..<rows {
      // Flipped CGContext.draw maps buffer row 0 to rect.maxY (bottom) and rows-1 to rect.minY (top).
      let tileRow = minRow + (rows - 1 - r)
      let rowBase = r * cols * 4
      for c in 0..<cols {
        let color = safeMosaicTileColor(col: minCol + c, row: tileRow)
        let idx = rowBase + c * 4
        pixels[idx] = color.r
        pixels[idx + 1] = color.g
        pixels[idx + 2] = color.b
        pixels[idx + 3] = 255
      }
    }
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let provider = CGDataProvider(data: Data(pixels) as CFData),
      let image = CGImage(
        width: cols, height: rows, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: cols * 4, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { return nil }
    let gridRect = CGRect(
      x: CGFloat(minCol * tile), y: CGFloat(minRow * tile),
      width: CGFloat(cols * tile), height: CGFloat(rows * tile))
    return (image, gridRect)
  }
}
