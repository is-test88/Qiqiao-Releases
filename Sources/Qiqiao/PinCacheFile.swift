import CryptoKit
import Darwin
import Foundation

// The opt-in cache is mutable across launches. A name, or a successful ImageIO
// preview, cannot establish that these are the bytes the user pinned.
struct PinCacheFile: Codable, Equatable, Sendable {
  let volume: UUID
  let inode: UInt64
  let born: Int
  let nanos: Int
  let sha256: Data

  private init(_ url: URL, bytes: Data) throws {
    var info = stat()
    guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_size == bytes.count,
      let uuid = try url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString,
      let volume = UUID(uuidString: uuid)
    else { throw CocoaError(.fileReadCorruptFile) }
    self.volume = volume
    inode = info.st_ino
    born = info.st_birthtimespec.tv_sec
    nanos = info.st_birthtimespec.tv_nsec
    sha256 = Data(SHA256.hash(data: bytes))
  }

  static func store(_ png: Data, at url: URL) throws -> Self {
    guard png.count <= PinImage.maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
    try png.write(to: url, options: .atomic)
    return try Self(url, bytes: png)
  }

  @concurrent static func restore(_ url: URL, expected: Self?) async throws -> (image: PinImage, file: Self?) {
    let source = ShelfImageInput(url)
    let bytes = try snapshot(source)
    let identity = try Self(url, bytes: bytes)
    try source.verify()
    if let expected, expected != identity { throw CocoaError(.fileReadCorruptFile) }
    // Even a matching manifest cannot authorize ancillary chunks. Rebuild the
    // full-size raster, preserving P3 and 16-bit samples, before making a preview.
    try Task.checkCancellation()
    if let raster = PinRaster16(bytes) {
      do {
        let item = try raster.restored()
        try source.verify()
        return (item, item.png == bytes ? identity : nil)
      } catch PNGStripSource.Failure.unsupported {
        // A foreign ancillary chunk needs the full metadata scrub below.
      }
    }
    let safe: Data
    let isScroll: Bool
    if let rows = try PNGStripSource(pin: bytes, isScroll: expected != nil) {
      isScroll = rows.width > 50_000_000 / rows.height
      do { safe = try cleanCapture(rows, matching: bytes) }
      catch PNGStripSource.Failure.unsupported where !isScroll {
        safe = try ExportRasterAudit.cleanPNG(bytes, maximumBytes: PinImage.maximumBytes)
      }
    } else {
      isScroll = false
      safe = try ExportRasterAudit.cleanPNG(bytes, maximumBytes: PinImage.maximumBytes)
    }
    try Task.checkCancellation()
    let image = try await PinImage.make(safe, isScroll: isScroll)
    try source.verify()
    // Replace noncanonical bytes on the next save and backfill legacy manifests.
    return (image, safe == bytes ? identity : nil)
  }

  // The opt-in cache is already on disk. Snapshot larger entries into a
  // verified, unlinked inode, never a mutable mapping of the original path.
  private static func snapshot(_ source: ShelfImageInput) throws -> Data {
    if let count = source.byteCount, count >= LargeImageBuffer.threshold, count <= PinImage.maximumBytes,
      let data = try ImageWriteStream.mappedData(limit: count, { try $0.copyCapture(source) }) {
      return data
    }
    return try source.verifiedData(maximumBytes: PinImage.maximumBytes)
  }

  // Rebuild every row, including hidden RGB. Reuse the immutable
  // snapshot only if the freshly encoded file matches in full. This avoids
  // retaining a second large PNG for a canonical pin.
  private static func cleanCapture(_ rows: PNGStripSource, matching bytes: Data) throws -> Data {
    // Only an existing opt-in cache may use disk. The usual byte-identical
    // restore writes nothing. Legacy ImageIO encodings can differ from the
    // first header onward, so avoid retaining a full second PNG in memory.
    if bytes.count >= LargeImageBuffer.threshold,
      let result = try ImageWriteStream.optionalScratch(budget: UInt64(PinImage.maximumBytes), { scratch in
        if try identical(rows, to: bytes, onChange: scratch.appendToScratch) { return bytes }
        return try scratch.mappedSnapshot(allowingSave: false)
      }) { return result }
    var rebuilt: LargeImageBuffer?
    if try identical(rows, to: bytes, onChange: { data in
      if let rebuilt { return try rebuilt.append(data) }
      let buffer = try LargeImageBuffer(PinImage.maximumBytes)
      try buffer.append(data)
      rebuilt = buffer
    }) { return bytes }
    guard let rebuilt else { throw CocoaError(.fileReadCorruptFile) }
    return rebuilt.snapshot()
  }

  private static func identical(_ rows: PNGStripSource, to bytes: Data,
                                onChange append: @escaping (Data) throws -> Void) throws -> Bool {
    var count = 0
    var changed = false
    try rows.sanitizedPNG { chunk in
      guard chunk.count <= PinImage.maximumBytes - count else { throw CocoaError(.fileReadTooLarge) }
      defer { count += chunk.count }
      if changed { return try append(chunk) }
      let start = bytes.startIndex + count
      if chunk.count <= bytes.count - count, bytes[start..<(start + chunk.count)] == chunk { return }
      changed = true
      try append(bytes.prefix(count))
      try append(chunk)
    }
    if changed { return false }
    guard count == bytes.count else { throw CocoaError(.fileReadCorruptFile) }
    return true
  }
}
