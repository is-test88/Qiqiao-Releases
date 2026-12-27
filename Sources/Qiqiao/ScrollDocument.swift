import CoreGraphics
import Darwin
import Foundation
import Synchronization

// The editor, pixel picker and PNG exporter may request different crops of
// one long document. Keep the immutable RGB blocks, not all decoded rows.
final class ScrollDocument: Sendable {
  private struct Cache {
    var index = -1
    var bytes: Data
  }
  private let blocks: [ScrollArchive.Block]
  private let ends: [Int]
  private let cache: Mutex<Cache>

  private init(blocks: [ScrollArchive.Block], size: Int) throws {
    guard let capacity = blocks.lazy.map(\.count).max(), (1...min(size, 512 << 10)).contains(capacity)
    else { throw StitchError.render }
    // Queued viewport readers turn over on each scroll event. Releasing
    // these anonymous pages must not depend on an allocator pressure event.
    guard let scratch = mmap(nil, capacity, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0),
      scratch != MAP_FAILED else { throw StitchError.render }
    var ends = [Int](), bytes = Data(bytesNoCopy: scratch, count: capacity, deallocator: .unmap)
    var offset = 0
    for block in blocks {
      try Task.checkCancellation()
      // Verify every block before releasing the user's editable session.
      // The provider only receives immutable, memory-resident data.
      guard block.count > 0, block.count <= size - offset, !block.data.isEmpty, block.data.count <= block.count,
        bytes.withUnsafeMutableBytes({ block.load(into: $0.baseAddress!) })
      else { throw StitchError.render }
      offset += block.count
      ends.append(offset)
    }
    guard offset == size, !blocks.isEmpty else { throw StitchError.render }
    self.blocks = blocks
    self.ends = ends
    cache = Mutex(Cache(bytes: bytes))
  }

  private func read(into output: UnsafeMutableRawPointer, offset: Int, count: Int) -> Int {
    guard offset >= 0, let size = ends.last, offset < size, count > 0 else { return 0 }
    let end = offset + min(count, size - offset)
    return cache.withLock { state in
      var position = offset
      while position < end {
        var i = state.index
        if i < 0 || position < ends[i] - blocks[i].count || position >= ends[i] {
          var lo = 0, hi = ends.count
          while lo < hi {
            let mid = lo + (hi - lo) / 2
            if position < ends[mid] { hi = mid } else { lo = mid + 1 }
          }
          i = lo
          state.index = -1
          guard state.bytes.withUnsafeMutableBytes({ blocks[i].load(into: $0.baseAddress!) })
          else { return position - offset }
          state.index = i
        }
        let length = min(end, ends[i]) - position
        let from = position - (ends[i] - blocks[i].count)
        state.bytes.withUnsafeBytes { bytes in
          (output + (position - offset)).copyMemory(from: bytes.baseAddress! + from, byteCount: length)
        }
        position += length
      }
      return position - offset
    }
  }

  static func image(width: Int, height: Int, blocks: [ScrollArchive.Block],
    space: CGColorSpace? = CGColorSpace(name: CGColorSpace.sRGB),
    info: CGBitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)) throws -> CGImage {
    guard width > 0, height > 0, width <= Int.max / 4 / height else { throw StitchError.limit }
    let size = width * height * 4
    let reader = try ScrollDocument(blocks: blocks, size: size)
    guard let space, let result = raster(width: width, height: height, space: space,
      info: info, read: reader.read) else { throw StitchError.render }
    return result
  }

  // Both archived rows and live window tiles need a random-access provider.
  // The closure retains the immutable source until its last crop is released.
  private final class Reader: Sendable {
    let read: @Sendable (UnsafeMutableRawPointer, Int, Int) -> Int
    init(_ read: @escaping @Sendable (UnsafeMutableRawPointer, Int, Int) -> Int) { self.read = read }
  }

  static func raster(width: Int, height: Int, space: CGColorSpace, info: CGBitmapInfo,
    read: @escaping @Sendable (UnsafeMutableRawPointer, Int, Int) -> Int) -> CGImage? {
    guard width > 0, height > 0, width <= Int.max / 4 / height else { return nil }
    let size = width * height * 4
    var callbacks = CGDataProviderDirectCallbacks(
      version: 0, getBytePointer: nil, releaseBytePointer: nil,
      getBytesAtPosition: { info, dst, offset, count in
        guard let info, let start = Int(exactly: offset) else { return 0 }
        return Unmanaged<Reader>.fromOpaque(info).takeUnretainedValue().read(dst, start, count)
      },
      releaseInfo: { if let info = $0 { Unmanaged<Reader>.fromOpaque(info).release() } })
    let owner = Unmanaged.passRetained(Reader(read))
    guard let provider = CGDataProvider(directInfo: owner.toOpaque(), size: off_t(size), callbacks: &callbacks)
    else { owner.release(); return nil }
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: width * 4, space: space, bitmapInfo: info,
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }

  // Drawing the full provider, even into a small window, makes Quartz ask
  // for the entire raster. Use integer reduction steps so adjacent strips
  // share one sampling grid. The last incomplete row has its own coverage.
  @concurrent static func preview(_ image: CGImage) async throws -> CGImage? {
    try Task.checkCancellation()
    let w = image.width, h = image.height
    var factor = 1
    while ((w + factor - 1) / factor) * ((h + factor - 1) / factor) > 1_048_576 { factor *= 2 }
    guard factor > 1 else { return nil }
    let width = (w + factor - 1) / factor, height = (h + factor - 1) / factor
    let rows = max(1, (1 << 20) / (w * 4 * factor)) * factor
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw StitchError.render }
    c.interpolationQuality = .medium
    c.setBlendMode(.copy)
    var y = 0
    while y < h {
      try Task.checkCancellation()
      let available = min(rows, h - y)
      let length = available < factor ? available : available - available % factor
      let targetRows = max(1, length / factor)
      try autoreleasepool {
        guard let source = image.cropping(to: CGRect(x: 0, y: y, width: w, height: length))
        else { throw StitchError.render }
        c.draw(source, in: CGRect(x: 0, y: height - y / factor - targetRows, width: width, height: targetRows))
      }
      y += length
    }
    guard let preview = c.makeImage() else { throw StitchError.render }
    return preview
  }

  // Clip a single, continuous sampling grid to the current crop. If a larger
  // display needs more resolution, draw the source at native precision.
  static func drawPreview(_ image: CGImage, size: CGSize, crop: CGRect,
    in bounds: CGRect, context: CGContext) -> Bool {
    guard !crop.isEmpty, !bounds.isEmpty else { return false }
    let sx = bounds.width / crop.width, sy = bounds.height / crop.height
    let full = CGRect(x: bounds.minX - crop.minX * sx, y: bounds.minY - (size.height - crop.maxY) * sy,
                      width: size.width * sx, height: size.height * sy)
    let device = context.convertToDeviceSpace(full)
    guard device.width <= CGFloat(image.width), device.height <= CGFloat(image.height) else { return false }
    context.saveGState()
    defer { context.restoreGState() }
    context.clip(to: bounds)
    context.draw(image, in: full)
    return true
  }
}
