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

  struct MosaicColor: Equatable {
    let red, green, blue: Int
    static let fallback = Self(red: 198, green: 203, blue: 211)
    var color: CGColor {
      CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }
  }

  /// Top-left, integral pixel coordinates. Subtract *every* expanded mask from
  /// each side before asking Core Graphics for any pixels. A neighbor might
  /// cover part of a side, even if the two original rectangles never touch.
  private static func publicEdges(around box: CGRect, canvas: CGRect, excluding covers: [CGRect]) -> [CGRect] {
    let ring = box.insetBy(dx: -1, dy: -1)
    let edges = [
      CGRect(x: ring.minX, y: ring.minY, width: ring.width, height: 1),
      CGRect(x: ring.minX, y: box.maxY, width: ring.width, height: 1),
      CGRect(x: ring.minX, y: box.minY, width: 1, height: box.height),
      CGRect(x: box.maxX, y: box.minY, width: 1, height: box.height),
    ]
    var result: [CGRect] = []
    for edge in edges {
      let line = edge.intersection(canvas)
      guard !line.isEmpty else { continue }
      let horizontal = line.height == 1
      func start(_ r: CGRect) -> CGFloat { horizontal ? r.minX : r.minY }
      func end(_ r: CGRect) -> CGFloat { horizontal ? r.maxX : r.maxY }
      var cursor = start(line)
      func emit(until limit: CGFloat) {
        guard limit > cursor else { return }
        result.append(horizontal
          ? CGRect(x: cursor, y: line.minY, width: limit - cursor, height: 1)
          : CGRect(x: line.minX, y: cursor, width: 1, height: limit - cursor))
      }
      let overlaps = covers.filter { !$0.intersection(line).isEmpty }.sorted { start($0) < start($1) }
      for overlap in overlaps {
        emit(until: min(start(overlap), end(line)))
        cursor = max(cursor, end(overlap))
        if cursor >= end(line) { break }
      }
      emit(until: end(line))
    }
    return result
  }

  static func mosaicBackground(
    around rect: CGRect, in source: CGImage?, canvas size: CGSize, excluding covers: [CGRect]
  ) -> MosaicColor {
    let canvas = CGRect(origin: .zero, size: size)
    let box = rect.intersection(canvas)
    guard let source, !box.isEmpty, size == CGSize(width: source.width, height: source.height),
      let space = CGColorSpace(name: CGColorSpace.sRGB) else { return .fallback }
    var bins = [Int](repeating: 0, count: 3 * 256)
    var count = 0
    let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    for edge in publicEdges(around: box, canvas: canvas, excluding: covers) {
      // One-pixel strips at 1:1. Resizing the original or sampling the view
      // could interpolate a private pixel into a public neighbor.
      let w = Int(edge.width), h = Int(edge.height)
      guard let strip = source.cropping(to: edge), strip.width == w, strip.height == h,
        let row = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
          space: space, bitmapInfo: format),
        let bytes = row.data?.assumingMemoryBound(to: UInt8.self)
      else { continue }
      row.interpolationQuality = .none
      row.setBlendMode(.copy)
      row.draw(strip, in: CGRect(origin: .zero, size: edge.size))
      withExtendedLifetime(row) {
        for i in stride(from: 0, to: w * h * 4, by: 4) where bytes[i + 3] == 255 {
          bins[Int(bytes[i])] += 1
          bins[256 + Int(bytes[i + 1])] += 1
          bins[512 + Int(bytes[i + 2])] += 1
          count += 1
        }
      }
    }
    guard count > 0 else { return .fallback }
    func median(_ channel: Int) -> Int {
      var cumulative = 0
      var lower = 0
      for value in 0..<256 {
        let previous = cumulative
        cumulative += bins[channel * 256 + value]
        if previous <= (count - 1) / 2 { lower = value }
        if cumulative > count / 2 { return (lower + value) / 2 }
      }
      return 0
    }
    return MosaicColor(red: median(0), green: median(1), blue: median(2))
  }

  static func safeMosaicTileSize(for size: CGSize) -> Int {
    let basis = min(size.width, size.height)
    guard basis.isFinite, basis > 0 else { return 12 }
    return max(8, min(16, Int((basis / 48).rounded())))
  }

  private static let shades = [-44, -31, -19, -6, 6, 19, 31, 44]

  private static func shade(col: Int, row: Int) -> Int {
    var z = UInt64(bitPattern: Int64(col)) &* 0x9E37_79B9_7F4A_7C15
    z ^= UInt64(bitPattern: Int64(row)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    z ^= z >> 31
    return shades[Int(z % UInt64(shades.count))]
  }

  // The grid uses only one public color and canvas coordinates. On white or
  // black, bias the shades slightly toward mid-gray to keep the texture visible.
  static func safeMosaicGrid(
    covering rect: CGRect, canvas size: CGSize, background: MosaicColor
  ) -> (image: CGImage, rect: CGRect)? {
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
    let brightness = (54 * background.red + 183 * background.green + 19 * background.blue) / 256
    let bias = (128 - brightness) * 3 / 8
    for r in 0..<rows {
      // Flipped CGContext.draw maps buffer row 0 to rect.maxY (bottom) and rows-1 to rect.minY (top).
      let tileRow = minRow + (rows - 1 - r)
      let rowBase = r * cols * 4
      for c in 0..<cols {
        let delta = shade(col: minCol + c, row: tileRow) + bias
        // Precompose 25% texture on the opaque public base in sRGB, once
        // per tile. Neither the display profile nor the old pixels under
        // a scaled preview can participate in the blend.
        func mix(_ value: Int) -> UInt8 {
          let overlay = Int(UInt8(clamping: value + delta))
          return UInt8((3 * value + overlay + 2) / 4)
        }
        let idx = rowBase + c * 4
        pixels[idx] = mix(background.red)
        pixels[idx + 1] = mix(background.green)
        pixels[idx + 2] = mix(background.blue)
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
