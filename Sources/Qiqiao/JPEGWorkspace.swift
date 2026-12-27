import CoreFoundation
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// ImageIO can collect a whole JPEG before calling a CGDataConsumer. In a
/// long-lived process the large, already freed blocks can stay dirty for
/// several more frames. Give just the growable CFData its own anonymous
/// pages. No change to the default allocator and no fixed CFData capacity.
enum JPEGWorkspace {
  // All payloads start at a 16-byte boundary. The header belongs to the
  // allocation itself, so no global table, locking or shared context is needed.
  private struct Header {
    var size: Int
    var reservation: Int
  }
  private static let prefix = MemoryLayout<Header>.stride

  private static func allocate(_ size: Int) -> UnsafeMutableRawPointer? {
    guard size > 0, size <= Int.max - prefix else { return nil }
    // Reserve address space only after the first few small chunks. At
    // quality 100 even a 5K frame may cross 64 MiB. Keep the common 50 MP
    // case within one mapping, without imposing a fixed output size.
    let reserve = size < 256 * 1024 ? size : max(size, 256 * 1024 * 1024)
    if let base = mmap(nil, reserve + prefix, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
      base != MAP_FAILED {
      base.storeBytes(of: Header(size: size, reservation: reserve), as: Header.self)
      return base + prefix
    }
    // A host unable to reserve extra pages can still allocate exactly what
    // the encoder requested. Keep a distinct tag for the matching free.
    guard let base = malloc(size + prefix) else { return nil }
    base.storeBytes(of: Header(size: size, reservation: 0), as: Header.self)
    return base + prefix
  }

  private static func release(_ bytes: UnsafeMutableRawPointer?) {
    guard let bytes else { return }
    let base = bytes - prefix
    let reservation = base.load(as: Header.self).reservation
    if reservation == 0 { free(base) } else { munmap(base, reservation + prefix) }
  }

  private static func resize(_ bytes: UnsafeMutableRawPointer?, _ size: Int) -> UnsafeMutableRawPointer? {
    guard let bytes else { return allocate(size) }
    guard size >= 0 else { return nil }
    if size == 0 { release(bytes); return nil }
    let base = bytes - prefix
    let old = base.load(as: Header.self)
    if size <= old.reservation {
      base.storeBytes(of: Header(size: size, reservation: old.reservation), as: Header.self)
      return bytes
    }
    guard let next = allocate(size) else { return nil }
    next.copyMemory(from: bytes, byteCount: min(size, old.size))
    release(bytes)
    return next
  }

  static func makeData() -> CFMutableData? {
    var context = CFAllocatorContext(version: 0, info: nil, retain: nil, release: nil, copyDescription: nil,
      allocate: { count, _, _ in JPEGWorkspace.allocate(count) }, reallocate: { bytes, count, _, _ in JPEGWorkspace.resize(bytes, count) },
      deallocate: { bytes, _ in JPEGWorkspace.release(bytes) }, preferredSize: nil)
    guard let allocator = CFAllocatorCreate(nil, &context)?.takeRetainedValue() else { return nil }
    return CFDataCreateMutable(allocator, 0)
  }

  // ImageIO's sequential encoder restarts on every MCU row. A multiple
  // of 128 lines spans whole cycles of eight restart markers for both
  // 8x8 (4:4:4) and 16x16 (4:2:0) units. Each band starts at RST0,
  // so only the final RST7 of each nonterminal band has to be restored.
  // Only consume our own fresh, opaque sRGB encodes. If ImageIO ever
  // changes the layout, discard the private staging file and encode normally.
  static func bands(_ image: CGImage, settings: CFDictionary) throws -> Data? {
    let width = image.width, height = image.height
    guard width > 0, height > 128, width <= 65_535, height <= 65_535,
      width * height >= 4 << 20, image.bitsPerPixel == 24, image.bitsPerComponent == 8,
      image.alphaInfo == .none, image.colorSpace?.name == CGColorSpace.sRGB else { return nil }
    let lines = 128 * max(1, (256 << 10) / (128 * width))
    var header: Data?
    do {
      return try ImageWriteStream.mappedData(limit: 256 << 20) { sink in
        for y in stride(from: 0, to: height, by: lines) {
          try Task.checkCancellation()
          try autoreleasepool {
            let rows = min(lines, height - y)
            guard let band = image.cropping(to: CGRect(x: 0, y: y, width: width, height: rows)),
              let data = makeData(),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(destination, band, settings)
            guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
            let bytes = data as Data
            guard let prefix = normalizedHeader(bytes, width: width, rows: rows, height: height)
            else { throw CocoaError(.fileWriteUnknown) }
            if let header {
              guard prefix == header else { throw CocoaError(.fileWriteUnknown) }
              try sink.write(contentsOf: Data([0xff, 0xd7]))
            } else {
              header = prefix
              try sink.write(contentsOf: prefix)
            }
            try sink.write(contentsOf: bytes.dropFirst(prefix.count).dropLast(2))
          }
        }
        try sink.write(contentsOf: Data([0xff, 0xd9]))
      }
    } catch {
      // No bytes have reached the caller. Preserve copy on a full disk.
      try Task.checkCancellation()
      return nil
    }
  }

  private static func normalizedHeader(_ data: Data, width: Int, rows: Int, height: Int) -> Data? {
    var frame: Data?, exif: Data?, restart: Data?, scan: Data?
    let clean = ExportRasterAudit.jpeg(data) { marker, payload in
      switch marker {
      case 0xc0: frame = payload
      case 0xe1: exif = payload
      case 0xdd: restart = payload
      case 0xda: scan = payload
      default: break
      }
    }
    guard clean, let frame, let scan, let restart, scan.first == 3,
      frame.count == 15, frame.first == 8,
      ExportRasterAudit.integer(frame.dropFirst().prefix(2)) == rows,
      ExportRasterAudit.integer(frame.dropFirst(3).prefix(2)) == width,
      frame.suffix(6).elementsEqual([2, 0x11, 1, 3, 0x11, 1]),
      data.count > scan.endIndex + 2 else { return nil }
    let sampling = frame[frame.startIndex + 7]
    let unit = sampling == 0x22 ? 16 : 8
    guard sampling == 0x11 || sampling == 0x22,
      ExportRasterAudit.integer(restart) == (width + unit - 1) / unit else { return nil }
    var prefix = Data(data.prefix(scan.endIndex))
    var value = UInt16(height).bigEndian
    let field = frame.startIndex + 1
    withUnsafeBytes(of: &value) { prefix.replaceSubrange(field..<(field + 2), with: $0) }
    if let exif {
      // rasterEXIF already checked the tags and types. Only rewrite the
      // known big-endian PixelYDimension immediately before the IFD end.
      let last = exif.suffix(16)
      guard exif.dropFirst(6).starts(with: [0x4d, 0x4d]),
        last.starts(with: [0xa0, 3, 0, 4, 0, 0, 0, 1]),
        ExportRasterAudit.integer(last.dropFirst(8).prefix(4)) == rows else { return nil }
      let y = last.startIndex + 10
      withUnsafeBytes(of: &value) { prefix.replaceSubrange(y..<(y + 2), with: $0) }
    }
    return prefix
  }
}
