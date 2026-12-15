import Foundation

// Foundation may emit UTF-8 path bytes without bit 11. Only normalize the
// private copy of the ZIP produced by our coordinator, never user archives.
enum ArchiveNames {
  static func normalize(_ url: URL) throws {
    let bytes = try Data(contentsOf: url, options: .alwaysMapped)
    let file = try FileHandle(forWritingTo: url)
    defer { try? file.close() }
    try inspect(bytes) { position, flags in
      try file.seek(toOffset: UInt64(position))
      try file.write(contentsOf: [UInt8(truncatingIfNeeded: flags), UInt8(flags >> 8)])
    }
  }

  static func inspect(_ data: Data, setFlags: (Int, Int) throws -> Void) throws {
    let invalid = CocoaError(.fileReadCorruptFile)
    func number(_ p: Int, _ size: Int = 2) throws -> Int {
      guard p >= 0, p <= data.count - size else { throw invalid }
      var result: UInt64 = 0
      for index in 0..<size { result |= UInt64(data[data.startIndex + p + index]) << (8 * index) }
      guard let value = Int(exactly: result), value <= Int.max - 262144 else { throw invalid }
      return value
    }
    // The coordinator never writes an archive comment.
    let end = data.count - 22
    guard try number(end, 4) == 0x0605_4b50, try number(end + 20) == 0, try number(end + 4, 4) == 0
    else { throw invalid }
    var count = try number(end + 10)
    var cursor = try number(end + 16, 4)
    var directoryEnd = end
    if end >= 76, try number(end - 20, 4) == 0x0706_4b50 {
      directoryEnd = try number(end - 12, 8)
      guard directoryEnd <= end - 76, try number(directoryEnd, 4) == 0x0606_4b50 else {
        throw invalid
      }
      count = try number(directoryEnd + 32, 8)
      cursor = try number(directoryEnd + 48, 8)
    }
    guard count > 0, cursor < directoryEnd, count <= (directoryEnd - cursor) / 46 else {
      throw invalid
    }
    let first = cursor
    for _ in 0..<count {
      try Task.checkCancellation()
      guard try number(cursor, 4) == 0x0201_4b50 else { throw invalid }
      let length = try number(cursor + 28)
      let name = cursor + 46
      let extra = name + length
      let extraEnd = try extra + number(cursor + 30)
      let next = try extraEnd + number(cursor + 32)
      guard length > 0, next <= directoryEnd else { throw invalid }
      var local = try number(cursor + 42, 4)
      if local == 0xffff_ffff {
        var i = extra
        while i + 4 <= extraEnd {
          let stop = try i + 4 + number(i + 2)
          guard stop <= extraEnd else { throw invalid }
          if try number(i) == 1 {
            var at = i + 4
            if try number(cursor + 24, 4) == 0xffff_ffff { at += 8 }
            if try number(cursor + 20, 4) == 0xffff_ffff { at += 8 }
            guard at + 8 <= stop else { throw invalid }
            local = try number(at, 8)
            break
          }
          i = stop
        }
      }
      let flags = try number(cursor + 8)
      guard local + 30 + length <= first, try number(local, 4) == 0x0403_4b50,
        try number(local + 26) == length, try number(local + 6) == flags
      else { throw invalid }
      let path = data[(data.startIndex + name)..<(data.startIndex + extra)]
      let start = data.startIndex + local + 30
      guard data[start..<(start + length)] == path, String(data: path, encoding: .utf8) != nil
      else { throw invalid }
      if flags & 0x800 == 0 {
        try setFlags(local + 6, flags | 0x800)
        try setFlags(cursor + 8, flags | 0x800)
      }
      cursor = next
    }
    guard cursor == directoryEnd else { throw invalid }
  }
}
