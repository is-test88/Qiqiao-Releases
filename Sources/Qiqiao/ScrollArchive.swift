import Compression
import CoreGraphics
import Foundation

// The live matcher needs its last viewport at once. Completed strips and
// inactive undo frames can stay losslessly packed in memory until requested.
// No persistent cache: a cancelled capture may contain private source pixels.
struct ScrollArchive: Sendable {
  struct Block: Sendable, Equatable {
    let count: Int
    let data: Data

    func load(into output: UnsafeMutableRawPointer) -> Bool {
      data.withUnsafeBytes { bytes in
        guard let base = bytes.baseAddress else { return false }
        if bytes.count == count {
          output.copyMemory(from: base, byteCount: count)
          return true
        }
        return compression_decode_buffer(output.assumingMemoryBound(to: UInt8.self), count,
          base.assumingMemoryBound(to: UInt8.self), bytes.count, nil, COMPRESSION_LZ4_RAW) == count
      }
    }
  }

  private struct Packed: Sendable {
    let width: Int
    let height: Int
    let space: CGColorSpace
    let info: CGBitmapInfo
    let blocks: [Block]

    // Bound scratch space even when archiving a Retina viewport.
    static func rows(_ width: Int) -> Int { max(1, (512 << 10) / (width * 4)) }

    private static func pack(width: Int, height: Int, allowRaw: Bool = false,
      read: (Int, Int) -> UnsafePointer<UInt8>) -> [Block]? {
      let rows = min(height, Self.rows(width))
      let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: width * 4 * rows)
      defer { buffer.deallocate() }
      // Share one anonymous allocation across a large strip's compressed
      // blocks. Only the packed prefix is touched and it goes away with the
      // last reader. Small strips stay on the heap to avoid a page per row.
      let storage = height > rows ? try? LargeImageBuffer(width * height * 4) : nil
      var regions = [(count: Int, range: Range<Int>)]()
      var blocks = [Block]()
      var offset = 0
      for y in stride(from: 0, to: height, by: rows) {
        if Task.isCancelled { return nil }
        let count = min(height - y, rows)
        let source = read(y, count), size = count * width * 4
        // Prefer the existing image for noisy frames. Never let failed
        // compression drop rows or shrink the undo window.
        let written = compression_encode_buffer(buffer, size - size / 8, source, size, nil, COMPRESSION_LZ4_RAW)
        guard written > 0 || allowRaw else { return nil }
        let payload = written > 0 ? Data(bytes: buffer, count: written) : Data(bytes: source, count: size)
        if let storage {
          do { try storage.append(payload) } catch { return nil }
          let end = offset + payload.count
          regions.append((size, offset..<end))
          offset = end
        } else {
          blocks.append(Block(count: size, data: payload))
        }
      }
      if let storage {
        let data = storage.snapshot()
        return regions.map { Block(count: $0.count, data: data[$0.range]) }
      }
      return blocks
    }

    // Pack directly from the locked ScreenCaptureKit buffer. Exclude row
    // padding and never retain the owner's rotating surface.
    init?(base: UnsafeRawPointer, width: Int, height: Int, rowBytes: Int,
      space: CGColorSpace, info: CGBitmapInfo) {
      guard width <= 131_072, space.model == .rgb else { return nil }
      let line = width * 4
      let scratch = line == rowBytes ? nil :
        UnsafeMutablePointer<UInt8>.allocate(capacity: min(height, Self.rows(width)) * line)
      defer { scratch?.deallocate() }
      guard let blocks = Self.pack(width: width, height: height, read: { y, count in
        let start = base.advanced(by: y * rowBytes)
        guard let scratch else { return start.assumingMemoryBound(to: UInt8.self) }
        for row in 0..<count {
          UnsafeMutableRawPointer(scratch + row * line).copyMemory(from: start + row * rowBytes, byteCount: line)
        }
        return UnsafePointer(scratch)
      }) else { return nil }
      self.width = width
      self.height = height
      self.space = space
      self.info = info
      self.blocks = blocks
    }

    // Drawing into the original format handles crops without copying the
    // full data provider (which might own a much larger parent image).
    init?(_ image: CGImage, normalize: Bool = false) {
      let width = image.width, height = image.height
      let info = normalize ? CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue) : image.bitmapInfo
      guard let space = normalize ? CGColorSpace(name: CGColorSpace.sRGB) : image.colorSpace,
        width > 0, width <= 131_072, height > 0, height <= Int.max / (width * 4)
      else { return nil }
      if !normalize {
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32, space.model == .rgb,
          image.decode == nil, image.renderingIntent == .defaultIntent,
          image.alphaInfo == .premultipliedLast || image.alphaInfo == .premultipliedFirst
        else { return nil }
      }
      let rows = min(height, Self.rows(width))
      let stride = width * 4
      guard let context = CGContext(data: nil, width: width, height: rows,
        bitsPerComponent: 8, bytesPerRow: stride, space: space, bitmapInfo: info.rawValue),
        let source = context.data?.assumingMemoryBound(to: UInt8.self)
      else { return nil }
      defer { withExtendedLifetime(context) {} }
      context.interpolationQuality = .none
      context.setBlendMode(.copy)
      guard let blocks = Self.pack(width: width, height: height, allowRaw: normalize, read: { y, _ in
        context.draw(image, in: CGRect(x: 0, y: rows - height + y, width: width, height: height))
        context.flush()
        return UnsafePointer(source)
      }) else { return nil }
      self.width = width
      self.height = height
      self.space = space
      self.info = info
      self.blocks = blocks
    }

    func image() throws -> CGImage {
      let rowBytes = width * 4
      return try ScrollPixels.make(width: width, height: height, stride: rowBytes, space: space, info: info) { bytes in
        let length = rowBytes * height
        var offset = 0
        for block in blocks {
          try Task.checkCancellation()
          guard block.count <= length - offset, block.load(into: bytes + offset) else { throw StitchError.render }
          offset += block.count
        }
        guard offset == length else { throw StitchError.render }
      }
    }
  }

  private enum Storage: Sendable { case original(CGImage), packed(Packed) }
  private let storage: Storage
  let width, height: Int

  // The capture producer owns these lossless blocks. A byte-for-byte
  // comparison is conclusive without touching either full decoded frame.
  func matchesPackedFrame(_ other: Self) -> Bool {
    guard width == other.width, height == other.height,
      case .packed(let a) = storage, case .packed(let b) = other.storage
    else { return false }
    return a.info == b.info && a.space == b.space && a.blocks == b.blocks
  }

  init(_ image: CGImage, compress: Bool = true) {
    width = image.width
    height = image.height
    if compress, let packed = Packed(image) { storage = .packed(packed) }
    else { storage = .original(image) }
  }

  init(bgra bytes: UnsafeRawBufferPointer, width: Int, height: Int, rowBytes: Int, space: CGColorSpace) throws {
    try Task.checkCancellation()
    guard let base = bytes.baseAddress, width > 0, height > 0,
      width <= rowBytes / 4, height <= bytes.count / rowBytes else { throw StitchError.changedSize }
    self.width = width
    self.height = height
    let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue |
      CGImageAlphaInfo.premultipliedFirst.rawValue)
    if let packed = Packed(base: base, width: width, height: height, rowBytes: rowBytes, space: space, info: info) {
      storage = .packed(packed)
    } else {
      try Task.checkCancellation()
      storage = .original(try ScrollPixels.make(width: width, height: height, stride: width * 4,
        space: space, info: info) { output in
        for row in 0..<height {
          (output + row * width * 4).copyMemory(from: base + row * rowBytes, byteCount: width * 4)
        }
      })
    }
  }

  func image() throws -> CGImage {
    switch storage {
    case .original(let image): return image
    case .packed(let packed): return try packed.image()
    }
  }

  // A previously matched viewport is only read for an overlap or edge.
  // Keep it crop-readable without retaining another full decoded frame.
  func cropSource() throws -> CGImage {
    switch storage {
    case .original(let image): return image
    case .packed(let packed):
      return try ScrollDocument.image(width: width, height: height, blocks: packed.blocks,
        space: packed.space, info: packed.info)
    }
  }

  // The strip cache already uses upright sRGB RGBA. Share those blocks with
  // the editor. Only normalize the two live edges and uncompressed strips.
  func rgbaBlocks() throws -> [Block] {
    if case .packed(let packed) = storage, packed.space.name == CGColorSpace.sRGB,
      packed.info.rawValue == CGImageAlphaInfo.premultipliedLast.rawValue { return packed.blocks }
    guard let packed = try Packed(image(), normalize: true) else { throw StitchError.render }
    return packed.blocks
  }
}
