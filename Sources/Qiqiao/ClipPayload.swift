import AppKit

// Only single-flavor UTF-8 records can opt in. The wrapper's immutable stored
// value is never encoded as an archive tag. Old readers still receive [Part].
@propertyWrapper struct ClipPayload: Codable, Sendable, Hashable {
  private static let key = NSPasteboard.PasteboardType.string.rawValue
  private final class Text: Sendable {
    let blocks: SheetBlocks
    init(_ blocks: SheetBlocks) { self.blocks = blocks }
  }
  private enum Storage: Sendable {
    case raw([Clip.Part])
    case text(Text)
  }
  private let storage: Storage
  private static func singleText(_ parts: [Clip.Part]) -> Data? {
    guard parts.count == 1, parts[0].count == 1 else { return nil }
    return parts[0][key]
  }

  init(wrappedValue parts: [Clip.Part]) {
    if let data = Self.singleText(parts), let blocks = SheetBlocks.compactText(data) {
      storage = .text(Text(blocks))
    } else {
      storage = .raw(parts)
    }
  }

  var text: SheetBlocks? {
    if case .text(let value) = storage { return value.blocks }
    return nil
  }

  // A compact entry can only be a single, byte-verified UTF-8 flavor.
  // Revalidating types should not materialize a full second copy on load.
  var validForArchive: Bool {
    switch storage {
    case .text: return Clip.safe([Self.key])
    case .raw(let parts):
      return parts.count <= 64 && parts.allSatisfy(Clip.validColorPart) && Clip.safe(parts.flatMap { $0.keys })
    }
  }

  var resolved: [Clip.Part]? {
    switch storage {
    case .raw(let parts): return parts
    case .text(let value):
      let blocks = value.blocks
      // A large copy should not leave a spare full-sized buffer in malloc.
      if let buffer = try? LargeImageBuffer(blocks.count) {
        for i in blocks.ranges.indices {
          guard let block = blocks.block(i), (try? buffer.append(block)) != nil else { return nil }
        }
        return [[Self.key: buffer.snapshot()]]
      }
      return blocks.unpack().map { [[Self.key: $0]] }
    }
  }

  var wrappedValue: [Clip.Part] {
    // Nothing from outside the process can construct a compressed value.
    // The immutable frames were fully decoded and byte-compared at admission.
    guard let parts = resolved else { preconditionFailure("Invalid verified clipboard frames") }
    return parts
  }

  init(from decoder: Decoder) throws {
    self.init(wrappedValue: try [Clip.Part](from: decoder))
  }
  func encode(to encoder: Encoder) throws {
    guard let parts = resolved else { throw CocoaError(.fileWriteUnknown) }
    try parts.encode(to: encoder)
  }

  // The live history admits at most 64 records this large. Bucket them by
  // original size and always compare actual content, even on a hash collision.
  func hash(into hasher: inout Hasher) {
    switch storage {
    case .raw(let parts):
      if let data = Self.singleText(parts), data.count >= 1 << 20 { hasher.combine(data.count) }
      else { hasher.combine(parts) }
    case .text(let value): hasher.combine(value.blocks.count)
    }
  }
  static func == (lhs: Self, rhs: Self) -> Bool {
    switch (lhs.storage, rhs.storage) {
    case (.raw(let a), .raw(let b)): return a == b
    case (.text(let a), .text(let b)):
      if a === b { return true }
      let x = a.blocks, y = b.blocks
      guard x.count == y.count, x.ranges.count == y.ranges.count else { return false }
      if x.bytes == y.bytes { return true }
      for i in x.ranges.indices {
        guard let first = x.block(i), let second = y.block(i), first == second else { return false }
      }
      return true
    case (.text(let value), .raw(let raw)), (.raw(let raw), .text(let value)):
      return singleText(raw).map(value.blocks.matches) ?? false
    }
  }

  // U+4E00 ... U+9FFF, including both continuation-byte checks.
  static func isHan(_ first: UInt8, _ second: UInt8, _ third: UInt8) -> Bool {
    (0xe4...0xe9).contains(first) && second & 0xc0 == 0x80 && third & 0xc0 == 0x80
      && (first != 0xe4 || second >= 0xb8)
  }

  // Both storage and search must fold text at identical, safe boundaries.
  // Otherwise keep the original field intact, including combining sequences.
  static func blockEnd(_ bytes: UnsafeRawBufferPointer, start: Int) -> Int? {
    let step = 128 * 1024
    var end = min(bytes.count, start + step)
    if end == bytes.count { return end }
    while end >= start + step / 2 {
      let c = bytes[end]
      if c == 9 || c == 10 || c == 13 || (c < 128 && bytes[end - 1] < 128) { return end }
      if end + 2 < bytes.count, isHan(c, bytes[end + 1], bytes[end + 2]),
        isHan(bytes[end - 3], bytes[end - 2], bytes[end - 1]) { return end }
      end -= 1
    }
    return nil
  }
}
