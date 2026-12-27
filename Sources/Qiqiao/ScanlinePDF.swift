import CoreGraphics
import Foundation

/// Natural paper, 8- or 16-bit RGB. A Quartz PDF context requests a whole
/// uncompressed page even with a lazy data provider. Emit one lossless image
/// and, where transparency is preserved, one soft mask per page.
enum ScanlinePDF {
  private enum Plane { case rgb, white, alpha }

  static func write(_ inputs: [PNGStripSource], pages: [CGSize], into file: ImageWriteStream,
                    preserveTransparency: Bool = true,
                    progress: @Sendable (Int) async -> Void) async throws {
    try Task.checkCancellation()
    guard !inputs.isEmpty, inputs.count == pages.count, file.count == 0
    else { throw CocoaError(.fileWriteUnknown) }

    var offsets = [UInt64]()
    func text(_ value: String) throws { try file.write(contentsOf: Data(value.utf8)) }
    func begin(_ id: Int) throws {
      guard id == offsets.count + 1 else { throw CocoaError(.fileWriteUnknown) }
      offsets.append(file.count)
      try text("\(id) 0 obj\n")
    }
    func stream(_ fields: String, _ bytes: Data) throws {
      try text("<< \(fields) /Length \(bytes.count) >>\nstream\n")
      try file.write(contentsOf: bytes)
      try text("\nendstream\nendobj\n")
    }

    try text("%PDF-1.5\n")
    try file.write(contentsOf: Data([0x25, 0xe2, 0xe3, 0xcf, 0xd3, 0x0a]))
    try begin(1)
    try text("<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
    try begin(2)
    // Each page has a page object and a drawing command. Its image planes
    // have separate, indirect lengths so we never seek back to patch a stream.
    let planes: [Plane] = preserveTransparency ? [.rgb, .alpha] : [.white]
    let objectsPerPage = 2 + planes.count * 2
    // Pages need not share a gamut. Rebuild each distinct profile from its
    // verified system name, never from the input's compressed iCCP payload.
    let firstProfile = 3
    var profiles: [PNGScanlines.Profile] = []
    let profileIDs = inputs.map { image in
      let profile = preserveTransparency ? image.profile : .sRGB
      if let index = profiles.firstIndex(of: profile) { return firstProfile + index }
      let id = firstProfile + profiles.count
      profiles.append(profile)
      return id
    }
    let firstPage = firstProfile + profiles.count
    let kids = inputs.indices.map { "\(firstPage + $0 * objectsPerPage) 0 R" }.joined(separator: " ")
    try text("<< /Type /Pages /Count \(inputs.count) /Kids [\(kids)] >>\nendobj\n")
    for (index, profile) in profiles.enumerated() {
      guard let space = CGColorSpace(name: profile.name), space.model == .rgb,
        let icc = space.copyICCData() as Data? else { throw PNGStripSource.Failure.unsupported }
      try begin(firstProfile + index)
      try stream("/N 3 /Alternate /DeviceRGB", icc)
    }

    for (index, image) in inputs.enumerated() {
      try Task.checkCancellation()
      try autoreleasepool {
        let paper = pages[index]
        guard (1...14_400).contains(paper.width), (1...14_400).contains(paper.height) else {
          throw CocoaError(.fileWriteUnknown)
        }
        // PDF numbers do not allow exponents. Preserve the aspect ratio of
        // very narrow images even where one paper dimension is clamped to 1.
        let scale = min(paper.width / CGFloat(image.width), paper.height / CGFloat(image.height))
        let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
        func number(_ value: CGFloat) -> String { String(format: "%.9f", Double(value)) }
        let box = "0 0 \(number(paper.width)) \(number(paper.height))"
        let origin = "\(number((paper.width - w) / 2)) \(number((paper.height - h) / 2))"
        let draw = "q\n\(number(w)) 0 0 \(number(h)) \(origin) cm\n/Im Do\nQ\n"
        let page = firstPage + index * objectsPerPage
        try begin(page)
        try text("<< /Type /Page /Parent 2 0 R /MediaBox [\(box)] /Contents \(page + 1) 0 R "
          + "/Resources << /XObject << /Im \(page + 2) 0 R >> >> >>\nendobj\n")
        try begin(page + 1)
        try stream("", Data(draw.utf8))
        let depth = preserveTransparency ? image.componentDepth : 8
        for (i, plane) in planes.enumerated() {
          let id = page + 2 + i * 2
          let space = plane == .alpha ? "/DeviceGray" : "[/ICCBased \(profileIDs[index]) 0 R]"
          let mask = plane == .rgb ? " /SMask \(page + 4) 0 R" : ""
          try begin(id)
          try text("<< /Type /XObject /Subtype /Image /Width \(image.width) /Height \(image.height) "
            + "/ColorSpace \(space)\(mask) /BitsPerComponent \(depth) /Filter /FlateDecode /Length \(id + 1) 0 R >>\nstream\n")
          let start = file.count
          try writePlane(image, plane: plane, depth: depth, into: file)
          let end = file.count
          guard end > start else { throw CocoaError(.fileWriteUnknown) }
          try text("\nendstream\nendobj\n")
          try begin(id + 1)
          try text("\(end - start)\nendobj\n")
        }
      }
      await progress(index + 1)
    }
    try Task.checkCancellation()

    // Binary cross-reference entries allow 64-bit offsets on large batches.
    let start = file.count
    try begin(offsets.count + 1)
    var table = Data(repeating: 0, count: 9)
    table.append(contentsOf: [255, 255]) // Object zero, free, generation 65535.
    for offset in offsets {
      table.append(1)
      withUnsafeBytes(of: offset.bigEndian) { table.append(contentsOf: $0) }
      table.append(contentsOf: [0, 0])
    }
    try stream("/Type /XRef /Size \(offsets.count + 1) /W [1 8 2] /Root 1 0 R", table)
    try text("startxref\n\(start)\n%%EOF\n")
  }

  private static func writePlane(_ image: PNGStripSource, plane: Plane, depth: Int, into file: ImageWriteStream) throws {
    // Re-reading a checked revision costs less memory than retaining a page
    // of alpha until the RGB stream has finished. No source IDAT is embedded.
    let blocks = try DeflateBlocks { try file.write(contentsOf: $0) }
    let bytesPerSample = depth / 8
    var row = Data(count: image.width * (plane == .alpha ? 1 : 3) * bytesPerSample)
    try image.readRows(convertedTo: plane == .white ? .sRGB : image.profile, depth: depth) { pixels in
      guard pixels.count == image.width * 4 * bytesPerSample else { throw CocoaError(.fileWriteUnknown) }
      let src = pixels.baseAddress!.assumingMemoryBound(to: UInt8.self)
      row.withUnsafeMutableBytes { raw in
        let dst = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
        if depth == 16 {
          // PNG and PDF both store high bytes first. The decoder's row can
          // be unaligned, so split it without rebinding it to native UInt16.
          let length = plane == .alpha ? 2 : 6
          let start = plane == .alpha ? 6 : 0
          for x in 0..<image.width {
            (raw.baseAddress! + x * length).copyMemory(from: pixels.baseAddress! + x * 8 + start,
                                                       byteCount: length)
          }
        } else if plane == .alpha {
          for x in 0..<image.width { dst[x] = src[4 * x + 3] }
        } else {
          for x in 0..<image.width {
            let a = src[4 * x + 3]
            if plane == .white && a < 255 {
              for j in 0..<3 {
                dst[3 * x + j] = PNGStripSource.overWhite(src[4 * x + j], alpha: a)
              }
            } else {
              dst[3 * x] = src[4 * x]
              dst[3 * x + 1] = src[4 * x + 1]
              dst[3 * x + 2] = src[4 * x + 2]
            }
          }
        }
      }
      try blocks.append(row)
    }
    try blocks.finish()
  }
}
