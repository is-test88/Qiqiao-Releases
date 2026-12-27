import Accelerate
import CoreGraphics
import Foundation
import zlib

/// The common ImageIO header for rendered captures and opt-in pin recovery.
/// Never forward the original ancillary chunks to a new output.
struct RenderedPNGHeader {
  let width, height: Int
  let depth: UInt8
  let profile: PNGScanlines.Profile
  let header: Data

  init?(_ png: Data, allowSystemRGB: Bool = false) {
    guard png.count >= 70, png[png.startIndex + 25] == 6 else { return nil }
    let depth = png[png.startIndex + 24]
    guard depth == 8 || depth == 16 else { return nil }
    let (w, h) = png.withUnsafeBytes {
      (Int($0.loadUnaligned(fromByteOffset: 16, as: UInt32.self).bigEndian),
       Int($0.loadUnaligned(fromByteOffset: 20, as: UInt32.self).bigEndian))
    }
    guard w > 0, w <= 131_072, h > 0, w <= 50_000_000 / h else { return nil }
    var profile: PNGScanlines.Profile = png.dropFirst(37).starts(with: "iCCP".utf8) ? .displayP3 : .sRGB
    guard let prefix = PNGScanlines.header(width: w, height: h, profile: profile, depth: Int(depth))
    else { return nil }
    var rest: Data
    if png.starts(with: prefix) {
      rest = png.dropFirst(prefix.count)
      let cicp = PNGScanlines.chunk("cICP", Data([12, 13, 0, 1]))
      if profile == .displayP3 && rest.starts(with: cicp) { rest = rest.dropFirst(cicp.count) }
    } else {
      // Some displays and editor sources use another system RGB profile.
      // Check the complete ICC data and optional cICP against a fresh blank
      // system bitmap. Output profiles are generated separately by name.
      guard allowSystemRGB, profile == .displayP3, png.starts(with: prefix.prefix(33)) else { return nil }
      let chunk = png.dropFirst(33)
      let size = Int(chunk.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
      guard size <= 65_536, chunk.count >= size + 12 else { return nil }
      let icc = chunk.dropFirst(8).prefix(size)
      guard chunk.starts(with: PNGScanlines.chunk("iCCP", icc)),
        let reference = ExportRasterAudit.verifiedPNGColor(icc) else { return nil }
      profile = .systemRGB(reference.name)
      rest = chunk.dropFirst(size + 12)
      if let cicp = reference.cicp, rest.starts(with: cicp) { rest = rest.dropFirst(cicp.count) }
    }
    if rest.dropFirst(4).starts(with: "eXIf".utf8) {
      let size = Int(rest.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
      guard (size == 56 || size == 68), rest.count >= size + 12 else { return nil }
      let exif = rest.dropFirst(8).prefix(size)
      guard ExportRasterAudit.rasterEXIF(exif), rest.starts(with: PNGScanlines.chunk("eXIf", exif))
      else { return nil }
      rest = rest.dropFirst(size + 12)
    }
    guard rest.dropFirst(4).starts(with: "IDAT".utf8) else { return nil }
    width = w
    height = h
    self.profile = profile
    self.depth = depth
    header = png.prefix(png.count - rest.count)
  }
}

/// A narrow reader for PNGScanlines output. Everything outside this profile
/// goes through the existing full color-managed path. Never forward IDATs:
/// even a valid deflate stream can contain extra data in block padding.
struct PNGStripSource: Sendable {
  enum Failure: Error { case unsupported, corrupt }
  let width: Int
  let height: Int
  let profile: PNGScanlines.Profile
  private let input: Input
  private let header: Data

  // History images never leave memory. File-backed exports still reopen
  // and verify the selected file before and after every sequential pass.
  enum Input: Sendable {
    case file(ShelfImageInput)
    case bytes(Data)

    func withReader<T>(_ body: (Int, (Int) throws -> Data?) throws -> T) throws -> T {
      switch self {
      case .file(let input):
        return try input.withReader { file, length in
          try body(length) { count in
            try autoreleasepool { try file.read(upToCount: count) }
          }
        }
      case .bytes(let data):
        var start = data.startIndex
        return try body(data.count) { count in
          guard count > 0, count <= data.endIndex - start else { return nil }
          defer { start += count }
          return data[start..<(start + count)]
        }
      }
    }
  }

  // A review can retain several screenfuls while SwiftUI changes selection.
  // Only an existing, flattened file may back a preview with reclaimable
  // pages. In-memory pins and history must stay entirely in memory.
  func preview(width: Int, height: Int, alpha: CGImageAlphaInfo, space: CGColorSpace,
               scratchBudget: UInt64 = .max,
               render: ((_ row: UnsafeRawBufferPointer) throws -> Void) throws -> Void) throws -> CGImage {
    guard width > 0, height > 0, width <= 50_000_000 / height, space.model == .rgb,
      alpha == .last || alpha == .premultipliedLast else { throw Failure.corrupt }
    let stride = width * 4, length = stride * height
    func draw(_ write: @escaping (UnsafeRawBufferPointer) throws -> Void) throws {
      var remaining = height
      try render { row in
        guard remaining > 0, row.count == stride else { throw Failure.corrupt }
        try write(row)
        remaining -= 1
      }
      guard remaining == 0 else { throw Failure.corrupt }
      try Task.checkCancellation()
    }
    if case .file = input, length >= 1_048_576,
      let bytes = try ImageWriteStream.optionalScratch(budget: min(scratchBudget, UInt64(length)),
        reserving: 2 * length, { stream in
          try draw(stream.appendToScratch)
          return try stream.mappedSnapshot(allowingSave: true)
        }) {
      // Once decoding has succeeded, a provider failure is not a storage
      // error. Never retry that allocation with an additional full bitmap.
      guard let provider = CGDataProvider(data: bytes as CFData),
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
          bytesPerRow: stride, space: space, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
      else { throw Failure.corrupt }
      return image
    }
    return try LargeImageBuffer.rgb(width: width, height: height, alpha: alpha, space: space) { base, _ in
      var cursor = base
      try draw { row in
        cursor.copyMemory(from: row.baseAddress!, byteCount: stride)
        cursor += stride
      }
    }
  }

  static func overWhite(_ channel: UInt8, alpha: UInt8) -> UInt8 {
    let a = Int(alpha)
    return UInt8(255 - a + (Int(channel) * a + 127) / 255)
  }

  init?(_ input: ShelfImageInput) throws {
    try self.init(.file(input))
  }

  /// The rendered-capture reader also supports native-depth rows. The
  /// ordinary reader keeps its narrower format and pin/history contracts.
  init?(rgbCapture input: ShelfImageInput) throws {
    let raster = try input.withReader { file, length -> RenderedPNGHeader? in
      guard let prefix = try file.read(upToCount: min(65_536, length)) else { return nil }
      return RenderedPNGHeader(prefix, allowSystemRGB: true)
    }
    guard let raster else { return nil }
    self.init(.file(input), raster: raster)
  }

  // A pin may come from either of the app's two PNG encoders. Recognize
  // ImageIO's exact color and raster headers without broadening the clipboard,
  // untrusted shelf, or oversized scroll readers.
  init?(pin bytes: Data, isScroll: Bool) throws {
    if bytes.count <= (isScroll ? 256 : 128) * 1024 * 1024,
      let raster = RenderedPNGHeader(bytes), raster.depth == 8 {
      self.init(.bytes(bytes), raster: raster)
    } else {
      try self.init(bytes: bytes, isScroll: isScroll)
    }
  }

  private init(_ input: Input, raster: RenderedPNGHeader) {
    self.input = input
    self.header = raster.header
    profile = raster.profile
    width = raster.width
    height = raster.height
  }

  // Only a verified long capture may exceed the ordinary photo limits.
  init?(bytes: Data, isScroll: Bool = false, maximumBytes: Int? = nil) throws {
    guard bytes.count <= (maximumBytes ?? ((isScroll ? 256 : 128) * 1024 * 1024)) else { return nil }
    try self.init(.bytes(bytes), maximumPixels: isScroll ? 160_000_000 : 50_000_000)
  }

  /// The history reader may also stream ImageIO's sRGB output. Keep this
  /// capability out of all native capture and delivery entry points.
  init?(history data: Data) throws {
    guard data.count <= 16 << 20 else { return nil }
    try self.init(.bytes(data), maximumPixels: 160_000_000, history: true)
  }

  private init?(_ input: Input, maximumPixels: Int = 50_000_000, history: Bool = false) throws {
    // ImageIO may read the entire compressed file just to answer a dimension
    // query. Match the signature, IHDR, a newly generated system profile,
    // both CRCs and the first chunk type. Never accept just an ICC name.
    let info = try input.withReader { length, read -> (Int, Int, PNGScanlines.Profile, Data)? in
      guard length >= 70, let bytes = try read(54), bytes.count == 54 else { return nil }
      let (w, h) = bytes.withUnsafeBytes { data in
        (Int(data.loadUnaligned(fromByteOffset: 16, as: UInt32.self).bigEndian),
         Int(data.loadUnaligned(fromByteOffset: 20, as: UInt32.self).bigEndian))
      }
      guard h > 0, w > 0, w <= 131_072, w <= maximumPixels / h else { return nil }
      let srgb = PNGScanlines.header(width: w, height: h)
      if bytes.starts(with: srgb), bytes.suffix(4).elementsEqual("IDAT".utf8) {
        return (w, h, .sRGB, srgb)
      }
      if history, bytes.starts(with: srgb), bytes.suffix(4).elementsEqual("eXIf".utf8) {
        // NSBitmapImageRep adds only the raster dimensions here. A rotation,
        // any other payload or another chunk requires the ImageIO fallback.
        let n = ExportRasterAudit.integer(bytes.dropFirst(srgb.count).prefix(4))
        guard n == 56 || n == 68, let rest = try read(n + 12), rest.count == n + 12,
          rest.suffix(4).elementsEqual("IDAT".utf8) else { return nil }
        let exif = rest.prefix(n)
        guard ExportRasterAudit.rasterEXIF(exif) else { return nil }
        let prefix = srgb + PNGScanlines.chunk("eXIf", exif)
        guard prefix == bytes + rest.prefix(n + 4) else { throw Failure.corrupt }
        return (w, h, .sRGB, prefix)
      }
      guard bytes.dropFirst(37).starts(with: "iCCP".utf8),
        let wide = PNGScanlines.header(width: w, height: h, profile: .displayP3),
        wide.starts(with: bytes), length >= wide.count + 24,
        let rest = try read(wide.count + 8 - bytes.count), rest.count == wide.count + 8 - bytes.count,
        rest.starts(with: wide.dropFirst(bytes.count)), rest.suffix(4).elementsEqual("IDAT".utf8)
      else { return nil }
      return (w, h, .displayP3, wide)
    }
    guard let (w, h, color, prefix) = info else { return nil }
    self.input = input
    self.header = prefix
    profile = color
    width = w
    height = h
  }

  var componentDepth: Int { Int(header[header.startIndex + 24]) }

  // Convert nonstandard transfer functions before reducing to an 8-bit
  // onscreen preview. Keep the actual original in its full color space.
  var previewProfile: PNGScanlines.Profile {
    guard case .systemRGB = profile else { return profile }
    return CGColorSpace(name: profile.name)?.isWideGamutRGB == true ? .displayP3 : .sRGB
  }

  /// The pointer is valid only within 'use'. Reopen and verify the revision
  /// for each pass. Do not publish any output until the trailer has passed.
  func readRows(convertedTo target: PNGScanlines.Profile? = nil,
                _ use: (UnsafeRawBufferPointer) throws -> Void) throws {
    try readRows(convertedTo: target ?? profile, depth: 8, use)
  }

  func readRows(convertedTo target: PNGScanlines.Profile, depth outputDepth: Int,
                _ use: (UnsafeRawBufferPointer) throws -> Void) throws {
    guard outputDepth == 8 || outputDepth == 16 else { throw Failure.unsupported }
    let depth = componentDepth
    if target == profile {
      if outputDepth == 8 { return try decodeRows(use) }
      if depth == 16 {
        return try Self.decodeRows(width: width, height: height, bytesPerPixel: 8, header: header, input: input, use)
      }
      // Replicate each byte so an 8-bit endpoint maps exactly to 0xffff.
      var expanded = Data(count: width * 8)
      return try decodeRows { row in
        try expanded.withUnsafeMutableBytes { (pixels: UnsafeMutableRawBufferPointer) in
          for i in row.indices {
            pixels.storeBytes(of: UInt16(row[i]) * 257, toByteOffset: 2 * i, as: UInt16.self)
          }
          try use(UnsafeRawBufferPointer(pixels))
        }
      }
    }
    // Both PNG and vImage use straight RGBA. Convert only where the
    // destination actually differs. A mixed collage uses a single P3 canvas.
    guard let from = CGColorSpace(name: profile.name), let to = CGColorSpace(name: target.name)
    else { throw Failure.unsupported }
    // Preserve linear-light and wide-gamut precision until after the color
    // transform. Quantizing a dark linear sample first can turn it black.
    func format(_ space: CGColorSpace, depth: Int) -> vImage_CGImageFormat {
      let order: CGBitmapInfo = depth == 16 ? .byteOrder16Big : .byteOrder32Big
      return vImage_CGImageFormat(bitsPerComponent: UInt32(depth), bitsPerPixel: UInt32(depth * 4),
        colorSpace: .passUnretained(space), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue | order.rawValue),
        version: 0, decode: nil, renderingIntent: .defaultIntent)
    }
    defer { withExtendedLifetime((from, to)) {} }
    var a = format(from, depth: depth), b = format(to, depth: outputDepth)
    guard let converter = vImageConverter_CreateWithCGImageFormat(&a, &b, nil, 0, nil)?.takeRetainedValue()
    else { throw Failure.unsupported }
    var output = Data(count: width * (outputDepth / 2))
    let flags = vImage_Flags(kvImageDoNotTile)
    try output.withUnsafeMutableBytes { converted in
      var destination = vImage_Buffer(data: converted.baseAddress, height: 1,
        width: vImagePixelCount(width), rowBytes: converted.count)
      var source = destination
      source.rowBytes = width * (depth / 2)
      let size = vImageConvert_AnyToAny(converter, &source, &destination, nil, flags | vImage_Flags(kvImageGetTempBufferSize))
      guard size >= 0 else { throw Failure.unsupported }
      var scratch = Data(count: size)
      try scratch.withUnsafeMutableBytes { work in
        try Self.decodeRows(width: width, height: height, bytesPerPixel: depth / 2, header: header, input: input) { row in
          source.data = UnsafeMutableRawPointer(mutating: row.baseAddress)
          guard vImageConvert_AnyToAny(converter, &source, &destination, work.baseAddress, flags) == kvImageNoError
          else { throw Failure.unsupported }
          // Coverage isn't a color channel. A floating-point color transform
          // can round 8-bit 128 to 0x807f rather than 0x8080, even for
          // straight alpha. Restore it from the original integer sample.
          for x in 0..<width {
            let alpha = depth == 8 ? UInt16(row[x * 4 + 3]) * 257
              : row.loadUnaligned(fromByteOffset: x * 8 + 6, as: UInt16.self).bigEndian
            if outputDepth == 16 {
              if alpha == 0 { converted.storeBytes(of: UInt64.zero, toByteOffset: x * 8, as: UInt64.self) }
              else { converted.storeBytes(of: alpha.bigEndian, toByteOffset: x * 8 + 6, as: UInt16.self) }
            } else {
              let value = UInt8((Int(alpha) + 128) / 257)
              if value == 0 { converted.storeBytes(of: UInt32.zero, toByteOffset: x * 4, as: UInt32.self) }
              else { converted[x * 4 + 3] = value }
            }
          }
          try use(UnsafeRawBufferPointer(converted))
        }
      }
    }
  }

  @inline(__always) static func predictor(_ filter: UInt8, left: Int, up: Int, corner: Int) -> UInt8 {
    switch filter {
    case 0: return 0
    case 1: return UInt8(left)
    case 2: return UInt8(up)
    case 3: return UInt8((left + up) / 2)
    default:
      let dl = abs(up - corner), du = abs(left - corner), dc = abs(left + up - 2 * corner)
      return UInt8(dl <= du && dl <= dc ? left : (du <= dc ? up : corner))
    }
  }

  // PNG filters operate on the unsanitized bytes. A visible pixel may
  // depend on the hidden RGB of its left, upper or upper-left neighbor.
  // Keep those predictors private and scrub each pixel sent to the caller.
  private static func reconstruct(_ row: UnsafeMutableRawBufferPointer,
    previous: UnsafeMutableRawBufferPointer, bytesPerPixel: Int) throws {
    let filter = row[0]
    guard filter <= 4 else { throw Failure.corrupt }
    let bytes = row.baseAddress! + 1
    let last = previous.baseAddress!
    let length = previous.count
    if bytesPerPixel == 4 && (filter == 0 || filter == 2) {
      var i = 0
      while i <= length - 16 {
        let delta = bytes.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
        let pixels = filter == 0 ? delta : delta &+ last.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
        last.storeBytes(of: pixels, toByteOffset: i, as: SIMD16<UInt8>.self)
        bytes.storeBytes(of: PNGScanlines.visible(pixels), toByteOffset: i, as: SIMD16<UInt8>.self)
        i += 16
      }
      while i < length {
        for j in i..<(i + 4) { previous[j] = (filter == 0 ? 0 : previous[j]) &+ row[j + 1] }
        let pixel = last.loadUnaligned(fromByteOffset: i, as: UInt32.self)
        bytes.storeBytes(of: pixel.littleEndian < 0x0100_0000 ? 0 : pixel, toByteOffset: i, as: UInt32.self)
        i += 4
      }
      return
    }

    // The PNG filters operate on individual bytes, even for 16-bit RGBA.
    // Reconstruct the row before replacing the predictor for the next line.
    for i in 0..<length {
      let left = i < bytesPerPixel ? 0 : Int(row[i + 1 - bytesPerPixel])
      let up = Int(previous[i])
      let corner = i < bytesPerPixel ? 0 : Int(previous[i - bytesPerPixel])
      row[i + 1] &+= predictor(filter, left: left, up: up, corner: corner)
    }
    last.copyMemory(from: bytes, byteCount: length)
    if bytesPerPixel == 8 {
      for i in stride(from: 1, to: row.count, by: 8) where (row[i + 6] | row[i + 7]) == 0 {
        bytes.storeBytes(of: UInt64(0), toByteOffset: i - 1, as: UInt64.self)
      }
      return
    }
    for i in stride(from: 1, to: row.count, by: 4) where row[i + 3] == 0 {
      row[i] = 0
      row[i + 1] = 0
      row[i + 2] = 0
    }
  }

  // A shelf promise can publish the staged file verbatim. If reconstruct
  // had to clear hidden color, the source itself must be rebuilt first.
  func validatedCapture(_ png: Data) throws -> Data {
    guard header == PNGScanlines.header(width: width, height: height, profile: profile)
    else { throw Failure.unsupported }
    var hidden = false
    try Self.decodeRows(width: width, height: height, bytesPerPixel: 4, header: header, input: input,
                        onHiddenColor: { hidden = true }) { _ in }
    return try hidden ? sanitizedPNG() : png
  }

  private func decodeRows(_ use: (UnsafeRawBufferPointer) throws -> Void) throws {
    if header[header.startIndex + 24] == 16 {
      var converted = Data(count: width * 4)
      try Self.decodeRows(width: width, height: height, bytesPerPixel: 8, header: header, input: input) { row in
        try converted.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
          for pixel in stride(from: 0, to: bytes.count, by: 4) {
            // Alpha values 1...128 are visible at 16 bits and disappear
            // when rounded to 8. Never retain their newly hidden color.
            if row.loadUnaligned(fromByteOffset: pixel * 2 + 6, as: UInt16.self).bigEndian <= 128 {
              bytes.storeBytes(of: UInt32.zero, toByteOffset: pixel, as: UInt32.self)
              continue
            }
            for index in pixel..<(pixel + 4) {
              let sample = row.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self)
              bytes[index] = UInt8((Int(sample.bigEndian) + 128) / 257)
            }
          }
          try use(UnsafeRawBufferPointer(bytes))
        }
      }
    } else {
      try Self.decodeRows(width: width, height: height, bytesPerPixel: 4, header: header, input: input, use)
    }
  }

  // Only callers that have independently validated the exact PNG header
  // can select the sample depth. The public 8-bit reader stays narrow.
  static func decodeRows(width: Int, height: Int, bytesPerPixel: Int, header: Data, input: Input,
    onHiddenColor: (() -> Void)? = nil, _ use: (UnsafeRawBufferPointer) throws -> Void) throws {
    guard (bytesPerPixel == 4 || bytesPerPixel == 8), width > 0, width <= 131_072, height > 0,
      width <= (bytesPerPixel == 8 ? 50_000_000 : 160_000_000) / height else { throw Failure.corrupt }
    try input.withReader { length, next in
      var remaining = length
      func read(_ count: Int) throws -> Data {
        guard count > 0, count <= remaining, let data = try next(count),
          data.count == count else { throw Failure.corrupt }
        remaining -= count
        return data
      }
      guard try read(header.count) == header else { throw Failure.corrupt }
      // The inflate state holds a back-pointer to this exact address.
      // Keep it stable across callbacks, even in optimized builds.
      let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
      stream.initialize(to: z_stream())
      defer { stream.deinitialize(count: 1); stream.deallocate() }
      guard inflateInit_(stream, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK
      else { throw Failure.corrupt }
      defer { inflateEnd(stream) }
      let rowBytes = width * bytesPerPixel
      var previous = Data(count: rowBytes)
      var row = Data(count: rowBytes + 1)
      var offset = 0, count = 0, ended = false
      func emit() throws {
        guard count < height else { throw Failure.corrupt }
        if count.isMultiple(of: 32) { try Task.checkCancellation() }
        try previous.withUnsafeMutableBytes { (prior: UnsafeMutableRawBufferPointer) in
          try row.withUnsafeMutableBytes { (decoded: UnsafeMutableRawBufferPointer) in
            try Self.reconstruct(decoded, previous: prior, bytesPerPixel: bytesPerPixel)
            if let onHiddenColor, memcmp(prior.baseAddress!, decoded.baseAddress! + 1, rowBytes) != 0 {
              onHiddenColor()
            }
            try use(UnsafeRawBufferPointer(rebasing: decoded.dropFirst()))
          }
        }
        offset = 0
        count += 1
      }

      func decompress(_ data: Data) throws {
        guard !ended else { throw Failure.corrupt }
        try data.withUnsafeBytes { bytes in
          stream.pointee.next_in = UnsafeMutablePointer(mutating: bytes.bindMemory(to: UInt8.self).baseAddress)
          stream.pointee.avail_in = uInt(bytes.count)
          defer { stream.pointee.next_in = nil; stream.pointee.next_out = nil }
          while stream.pointee.avail_in > 0 {
            let result = row.withUnsafeMutableBytes { buffer in
              stream.pointee.next_out = buffer.bindMemory(to: UInt8.self).baseAddress! + offset
              stream.pointee.avail_out = uInt(buffer.count - offset)
              return inflate(stream, Z_NO_FLUSH)
            }
            offset = row.count - Int(stream.pointee.avail_out)
            if offset == row.count { try emit() }
            if result == Z_STREAM_END {
              guard stream.pointee.avail_in == 0 else { throw Failure.corrupt }
              ended = true
            } else if result != Z_OK {
              throw Failure.corrupt
            }
          }
        }
      }

      var hasMetadata = false
      while remaining > 0 {
        try Task.checkCancellation()
        let size = try read(4).withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self).bigEndian) }
        let tag = try read(4)
        let dataChunk = tag.elementsEqual("IDAT".utf8)
        let endChunk = tag.elementsEqual("IEND".utf8)
        if !dataChunk && !endChunk {
          // A private ancillary chunk following the image requires a full
          // rebuild. Verify the entire stream before allowing that fallback.
          guard ended, let first = tag.first, (97...122).contains(first) else { throw Failure.corrupt }
          hasMetadata = true
        }
        guard size <= remaining - 4, !endChunk || size == 0, !dataChunk || !hasMetadata
        else { throw Failure.corrupt }
        var crc = tag.withUnsafeBytes { crc32_z(0, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
        var unread = size
        // IDAT boundaries are arbitrary, including zero-sized chunks and
        // chunks much larger than our encoder emits. Keep reads bounded.
        while unread > 0 {
          try Task.checkCancellation()
          let block = try read(min(unread, 65_536))
          crc = block.withUnsafeBytes { crc32_z(crc, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
          if dataChunk { try decompress(block) }
          unread -= block.count
        }
        guard try read(4).withUnsafeBytes({ $0.loadUnaligned(as: UInt32.self).bigEndian }) == crc else {
          throw Failure.corrupt
        }
        if endChunk {
          guard remaining == 0, ended, offset == 0, count == height else { throw Failure.corrupt }
          guard !hasMetadata else { throw Failure.unsupported }
          return
        }
      }
      throw Failure.corrupt
    }
  }

  @discardableResult func sanitizedPNG(preservingDepth: Bool = false, write: ((Data) throws -> Void)? = nil) throws -> Data {
    guard componentDepth == 8 || preservingDepth else { throw Failure.unsupported }
    let writer = try PNGScanlines(width: width, height: height, profile: profile, depth: componentDepth, write: write)
    try readRows(convertedTo: profile, depth: componentDepth) {
      try writer.append($0, rowBytes: $0.count, rows: 1, premultiplied: false)
    }
    return try writer.finish()
  }
}
