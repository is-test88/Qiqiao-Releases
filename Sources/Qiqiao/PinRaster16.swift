import CoreGraphics
import Foundation

/// The 16-bit RGBA PNGs emitted by ImageIO for unannotated screenshots.
/// Decode a row at a time. Rebuild the full-depth PNG independently from
/// the preview, without carrying any cache metadata or hidden RGB forward.
struct PinRaster16 {
  let width: Int
  let height: Int
  private let profile: PNGScanlines.Profile
  private let input: Data
  private let header: Data

  init?(_ png: Data) {
    guard png.count <= PinImage.maximumBytes, let raster = RenderedPNGHeader(png),
      raster.depth == 16 else { return nil }
    width = raster.width
    height = raster.height
    profile = raster.profile
    input = png
    header = raster.header
  }

  // ImageIO output can cost less than a sanitized PNG
  // made from exactly the same samples. Reserve enough for either version,
  // without ever holding two compressed images for a new in-memory pin.
  func prepare() throws -> (CGImage, Int) {
    var count = 0
    let preview = try rebuild(fileBacked: false) { block in
      count += block.count
      guard count <= PinImage.maximumBytes else { throw CocoaError(.fileReadTooLarge) }
    }
    return (preview, count)
  }

  // Only an existing opt-in cache can use anonymous file-backed output.
  private func rebuild(fileBacked: Bool, write: @escaping (Data) throws -> Void) throws -> CGImage {
    let writer = try PNGScanlines(width: width, height: height, profile: profile, depth: 16, write: write)
    let preview = try thumbnail(fileBacked: fileBacked) { row in
      try writer.append(row, rowBytes: row.count, rows: 1, premultiplied: false)
    }
    try writer.finish()
    return preview
  }

  func restored() throws -> PinImage {
    var preview: CGImage?
    let png: Data
    if width * height >= 1_048_576,
      let mapped = try ImageWriteStream.mappedData(limit: PinImage.maximumBytes, { destination in
        preview = try rebuild(fileBacked: true, write: destination.write(contentsOf:))
      }) {
      png = mapped
    } else {
      // The temporary inode may be unavailable. Keep the same canonical
      // encoder and capacity rules, using anonymous memory instead.
      let buffer = try LargeImageBuffer(PinImage.maximumBytes)
      preview = try rebuild(fileBacked: false, write: buffer.append)
      png = buffer.snapshot()
    }
    guard let preview else { throw CocoaError(.fileReadCorruptFile) }
    let item = PinImage(png: png, preview: preview)
    guard item.cost <= PinImage.maximumBytes else { throw CocoaError(.fileReadTooLarge) }
    return item
  }

  func thumbnail(fileBacked: Bool = false, visit: (UnsafeRawBufferPointer) throws -> Void = { _ in }) throws -> CGImage {
    let scale = min(1, 2048 / Double(max(width, height)))
    let w = max(1, Int((Double(width) * scale).rounded(.toNearestOrEven)))
    let h = max(1, Int((Double(height) * scale).rounded(.toNearestOrEven)))
    let size = w * h * 8
    let pixels: Data
    if fileBacked, let mapped = try ImageWriteStream.mappedData(limit: size, { stream in
      try downsample(width: w, height: h, visit: visit, emit: stream.write(contentsOf:))
    }) {
      pixels = mapped
    } else {
      let buffer = try LargeImageBuffer(size)
      try downsample(width: w, height: h, visit: visit, emit: buffer.append)
      pixels = buffer.snapshot()
    }
    let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
    guard pixels.count == size, let provider = CGDataProvider(data: pixels as CFData),
      let space = CGColorSpace(name: profile.name),
      let result = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w * 8,
        space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
        shouldInterpolate: true, intent: .defaultIntent)
    else { throw CocoaError(.fileReadCorruptFile) }
    return result
  }

  // Exact integer box coverage, including odd edges. Each source pixel
  // overlaps at most two target pixels per axis. Premultiply before averaging.
  private func downsample(width w: Int, height h: Int, visit: (UnsafeRawBufferPointer) throws -> Void,
                          emit: (Data) throws -> Void) throws {
    typealias RGBA = SIMD4<Int>
    let area = width * height
    var sums = [RGBA](repeating: .zero, count: w)
    var output = Data(count: w * 8)
    var remainingY = height
    try PNGStripSource.decodeRows(width: width, height: height, bytesPerPixel: 8,
      header: header, input: .bytes(input)) { row in
      try visit(row)
      let yWeight = min(remainingY, h)
      let finishesRow = remainingY == yWeight
      output.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) in
        var horizontal = RGBA.zero
        var remainingX = width, column = 0
        for x in 0..<width {
          let pixel = row.loadUnaligned(fromByteOffset: 8 * x, as: SIMD4<UInt16>.self)
          let a = Int(pixel.w.bigEndian)
          func channel(_ value: UInt16) -> Int {
            let sample = Int(value.bigEndian)
            return a == 65535 ? sample : (sample * a + 32767) / 65535
          }
          let color = RGBA(channel(pixel.x), channel(pixel.y), channel(pixel.z), a)
          let xWeight = min(remainingX, w)
          horizontal &+= color &* xWeight
          remainingX -= xWeight
          guard remainingX == 0 else { continue }
          let sum = sums[column] &+ horizontal &* yWeight
          if finishesRow {
            for i in 0..<4 {
              let value = UInt16((sum[i] + area / 2) / area)
              target.storeBytes(of: value.littleEndian, toByteOffset: 8 * column + 2 * i, as: UInt16.self)
            }
            sums[column] = horizontal &* (h - yWeight)
          } else { sums[column] = sum }
          column += 1
          horizontal = color &* (w - xWeight)
          remainingX = width - (w - xWeight)
        }
      }
      if finishesRow {
        try emit(output)
        remainingY = height - (h - yWeight)
      } else { remainingY -= yWeight }
    }
  }
}
