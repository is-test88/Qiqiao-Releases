import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Keep rasterization independent of the delivery and storage code. The
// privacy probes can then compare exactly the drawing used by the editor.
extension Flatten {
  @concurrent static func png(_ source: CGImage, marks: [Mark], isScroll: Bool = false,
                              storage: PNGScanlines.Storage = .memoryOnly) async throws -> Data {
    try Task.checkCancellation()
    if let bytes = try scanlines(source, marks: marks, isScroll: isScroll, storage: storage) { return bytes }
    guard let flat = image(source, marks: marks) else { throw CocoaError(.fileWriteUnknown) }
    return try encodePNG(flat)
  }

  // A strip has its own small raster, but marks, texture and sampling always
  // use the original image's coordinates. The precision matches image(_:marks:).
  static func scanlines(_ source: CGImage, marks: [Mark], isScroll: Bool = false,
                        storage: PNGScanlines.Storage = .memoryOnly) throws -> Data? {
    let w = source.width, h = source.height
    // Only the editor's own bounded scroll document can exceed the normal
    // input limit. The full-bitmap fallback keeps its smaller allocation cap.
    let budget = isScroll ? 160_000_000 : 50_000_000
    let depth = marks.isEmpty && source.bitsPerComponent > 8 ? 16 : 8
    let rowBytes = w * (depth / 2)
    guard w > 0, h > 0, w <= budget / h, w <= 131_072,
      let space = exportSpace(source, annotated: !marks.isEmpty), let profile = PNGScanlines.Profile(space),
      PNGScanlines.header(width: w, height: h, profile: profile, depth: depth) != nil
    else { return nil }
    return try PNGScanlines.rendered(width: w, height: h, profile: profile, depth: depth, storage: storage) { writer in
      try renderStrips(source, marks: marks, space: space, depth: depth) { _, bytes in
        try writer.append(bytes, rowBytes: rowBytes, rows: bytes.count / rowBytes)
      }
    }
  }

  // A stitched image is already flat. Avoid allocating a second full-size canvas.
  nonisolated static func encodePNG(_ flat: CGImage) throws -> Data {
    let output = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(dest, flat, [kCGImageDestinationEmbedThumbnail: false] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    return output as Data
  }
}
