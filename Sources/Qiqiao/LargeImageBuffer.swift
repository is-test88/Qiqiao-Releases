import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Large input and output PNGs can otherwise leave two full allocations
/// resident after the last pin closes. These are anonymous pages, never a
/// mapping of a mutable file. Only the initialized prefix is published.
final class LargeImageBuffer {
  static let threshold = 8 * 1024 * 1024
  private let storage: UnsafeMutableRawPointer
  private let capacity: Int
  private var count = 0
  private var overflow = false

  init(_ capacity: Int) throws {
    guard capacity > 0,
      let base = mmap(nil, capacity, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0),
      base != MAP_FAILED else { throw CocoaError(.fileReadTooLarge) }
    self.capacity = capacity
    storage = base
  }

  deinit { munmap(storage, capacity) }

  private var sealed = false

  func append(_ bytes: Data) throws {
    guard !sealed, bytes.count <= capacity - count else { throw CocoaError(.fileWriteUnknown) }
    bytes.copyBytes(to: storage.advanced(by: count).assumingMemoryBound(to: UInt8.self), count: bytes.count)
    count += bytes.count
  }

  func snapshot() -> Data {
    sealed = true
    return Data(bytesNoCopy: storage, count: count, deallocator: .custom { [self] _, _ in
      withExtendedLifetime(self) {}
    })
  }

  // The provider takes sole ownership of the initialized pages. Do not bridge
  // them through CFData, which can keep a second allocation in the heap.
  static func rgb(width: Int, height: Int, alpha: CGImageAlphaInfo, space: CGColorSpace,
                  fill: (UnsafeMutableRawPointer, Int) throws -> Void) throws -> CGImage {
    guard width > 0, height > 0, width <= 50_000_000 / height,
      alpha == .none || alpha == .last || alpha == .premultipliedLast
    else { throw CocoaError(.fileReadTooLarge) }
    let channels = alpha == .none ? 3 : 4
    let stride = channels * width, buffer = try LargeImageBuffer(stride * height)
    try fill(buffer.storage, stride)
    try Task.checkCancellation()
    let owner = Unmanaged.passRetained(buffer)
    guard let provider = CGDataProvider(dataInfo: owner.toOpaque(), data: buffer.storage, size: buffer.capacity,
      releaseData: { info, _, _ in
        if let info { Unmanaged<LargeImageBuffer>.fromOpaque(info).release() }
      }) else {
      owner.release()
      throw CocoaError(.fileReadTooLarge)
    }
    guard let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: channels * 8,
      bytesPerRow: stride, space: space, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { throw CocoaError(.fileReadCorruptFile) }
    return image
  }

  static func read(_ file: FileHandle, length: Int) throws -> Data {
    let buffer = try LargeImageBuffer(length)
    while buffer.count < length {
      try Task.checkCancellation()
      let n = Darwin.read(file.fileDescriptor, buffer.storage.advanced(by: buffer.count),
                          min(length - buffer.count, 1024 * 1024))
      if n < 0 && errno == EINTR { continue }
      guard n > 0 else { throw ShelfImages.Failure.sourceChanged }
      buffer.count += n
    }
    return buffer.snapshot()
  }

  static func png(_ image: CGImage, limit: Int) throws -> Data {
    let buffer = try LargeImageBuffer(limit)
    var callbacks = CGDataConsumerCallbacks(putBytes: { info, bytes, count in
      guard let info else { return 0 }
      let output = Unmanaged<LargeImageBuffer>.fromOpaque(info).takeUnretainedValue()
      guard !output.overflow, count >= 0, count <= output.capacity - output.count else {
        output.overflow = true
        return 0
      }
      output.storage.advanced(by: output.count).copyMemory(from: bytes, byteCount: count)
      output.count += count
      return count
    }, releaseConsumer: nil)
    let encoded = withExtendedLifetime(buffer) {
      guard let consumer = CGDataConsumer(info: Unmanaged.passUnretained(buffer).toOpaque(), cbks: &callbacks),
        let destination = CGImageDestinationCreateWithDataConsumer(consumer, UTType.png.identifier as CFString, 1, nil)
      else { return false }
      CGImageDestinationAddImage(destination, image, [kCGImageDestinationEmbedThumbnail: false] as CFDictionary)
      return CGImageDestinationFinalize(destination)
    }
    guard encoded, !buffer.overflow, buffer.count > 0 else { throw CocoaError(.fileWriteUnknown) }
    return buffer.snapshot()
  }
}
