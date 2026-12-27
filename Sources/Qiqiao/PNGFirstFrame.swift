import Foundation
import ImageIO

/// ImageIO index zero can refer to the second animation frame when an APNG
/// has a separate poster. Build a still from the same stream verified by
/// PNGStreamAudit. The poster and later animation bytes never enter ImageIO
/// as part of the selected raster.
struct PNGFirstFrame {
  let count: Int
  let poster: Bool
  let canvasWidth, canvasHeight, width, height, x, y: Int

  private func still(_ input: Data) throws -> Data {
    var result = Data(input.prefix(8)), cursor = input.startIndex + 8
    var controlled = false, pixels = false
    while input.endIndex - cursor >= 12 {
      try Task.checkCancellation()
      let size = ExportRasterAudit.integer(input[cursor..<(cursor + 4)])
      guard size <= input.endIndex - cursor - 12 else { throw CaptureImageImport.Failure.invalid }
      let kind = String(decoding: input[(cursor + 4)..<(cursor + 8)], as: UTF8.self)
      let end = cursor + size + 12
      if kind == "IEND" || (kind == "fcTL" && controlled) { break }
      switch kind {
      case "IHDR":
        guard size == 13 else { throw CaptureImageImport.Failure.invalid }
        var header = Data()
        for value in [width, height] {
          withUnsafeBytes(of: UInt32(value).bigEndian) { header.append(contentsOf: $0) }
        }
        header.append(input[(cursor + 16)..<(end - 4)])
        result.append(PNGScanlines.chunk("IHDR", header))
      case "fcTL": controlled = true
      case "IDAT" where !poster:
        result.append(input[cursor..<end])
        pixels = true
      case "fdAT" where poster && controlled:
        guard size >= 4 else { throw CaptureImageImport.Failure.invalid }
        // Change the type and checksum, dropping the sequence number. Each
        // split is independent of row and DEFLATE block boundaries.
        var start = cursor + 12
        while start < end - 4 {
          try Task.checkCancellation()
          let next = min(end - 4, start + 65_536)
          result.append(PNGScanlines.chunk("IDAT", input[start..<next]))
          start = next
          pixels = true
        }
      case "PLTE", "tRNS", "sRGB", "iCCP", "cICP", "gAMA", "cHRM", "sBIT", "eXIf":
        if !pixels { result.append(input[cursor..<end]) }
      default: break
      }
      cursor = end
    }
    guard controlled, pixels else { throw CaptureImageImport.Failure.invalid }
    result.append(PNGScanlines.chunk("IEND", Data()))
    return result
  }

  func decode(_ data: Data, orientation: Int) throws -> CGImage {
    let swap = orientation >= 5
    let options: [CFString: Any] = [
      kCGImageSourceThumbnailMaxPixelSize: max(width, height),
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
    ]
    guard (1...8).contains(orientation),
      let source = CGImageSourceCreateWithData(try still(data) as CFData, nil),
      CGImageSourceGetCount(source) == 1,
      let frame = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      frame.width == (swap ? height : width), frame.height == (swap ? width : height),
      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw CaptureImageImport.Failure.invalid }
    try Task.checkCancellation()
    if width == canvasWidth && height == canvasHeight { return frame }
    // APNG starts from transparent black. Both blend modes give the same
    // result on this canvas. Disposal applies only after the first frame.
    let dx = [2, 3, 7, 8].contains(orientation) ? canvasWidth - x - width : x
    let dy = [3, 4, 6, 7].contains(orientation) ? canvasHeight - y - height : y
    let w = swap ? canvasHeight : canvasWidth, h = swap ? canvasWidth : canvasHeight
    let rgb = frame.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
    let depth = frame.bitsPerComponent > 8 ? 16 : 8
    let order: CGBitmapInfo = depth == 16 ? .byteOrder16Little : []
    guard let space = rgb ?? CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: depth, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | order.rawValue)
    else { throw CaptureImageImport.Failure.invalid }
    context.clear(CGRect(x: 0, y: 0, width: w, height: h))
    context.setBlendMode(.copy)
    context.draw(frame, in: CGRect(x: swap ? dy : dx, y: h - (swap ? dx : dy) - frame.height,
                                   width: frame.width, height: frame.height))
    guard let result = context.makeImage() else { throw CaptureImageImport.Failure.invalid }
    return result
  }
}
