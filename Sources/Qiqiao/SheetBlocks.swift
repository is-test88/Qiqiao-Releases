import AppKit
import Compression

// Spreadsheet frames end on cell boundaries. Large plain text can reuse the
// codec in memory only. It is never tagged or persisted as a spreadsheet.
struct SheetBlocks: Sendable {
  static let tag = "local.qiqiao.tsv.blocks.v1"
  static let maxInput = 128 << 20
  static let budget = 16 << 20
  private static let denseFlag = 1 << 31
  private static let stride = 256 << 10
  let bytes: Data
  let ranges: [Range<Int>]
  let count: Int

  // The cost of a rich export scales with cell count, not just UTF-8 size.
  // A sparse range can have tens of thousands of cells in only a few KiB.
  static func prefersText(_ data: Data) -> Bool {
    if data.count >= 64 << 10 { return true }
    var separators = 0
    for byte in data where byte == 9 || byte == 10 || byte == 13 {
      separators += 1
      if separators >= 1024 { return true }
    }
    return false
  }

  // Require repeated column counts. A single tab in styled prose is not a grid.
  static func looksLikeGrid(_ data: Data, minimumTabs: Int = 1) -> Bool {
    var tabs = 0, previous = 0
    for byte in data.prefix(65536) {
      if byte == 9 { tabs += 1 }
      if byte == 10 || byte == 13 {
        if tabs >= minimumTabs && previous == tabs { return true }
        if tabs != 0 { previous = tabs }
        tabs = 0
      }
    }
    return tabs >= minimumTabs && previous == tabs && data.count <= 65536
  }

  static func pack(_ data: Data) -> Data? {
    guard data.count <= maxInput, data.count >= 2 << 20,
      data.prefix(65536).contains(9), data.prefix(65536).contains(where: { $0 == 10 || $0 == 13 }) else { return nil }
    return encode(data, plainText: false)
  }

  static func compactText(_ data: Data) -> SheetBlocks? {
    guard (1 << 20 ... budget).contains(data.count), !looksLikeGrid(data),
      let bytes = encode(data, plainText: true), let blocks = SheetBlocks(bytes),
      blocks.matches(data) else { return nil }
    return blocks
  }

  // Compare every byte before releasing the original. Non-zero Data slice
  // offsets are valid, including pasteboard parts decoded from an archive.
  func matches(_ data: Data) -> Bool {
    guard count == data.count else { return false }
    var start = data.startIndex
    for i in ranges.indices {
      guard let decoded = block(i), decoded == data[start..<(start + decoded.count)] else { return false }
      start += decoded.count
    }
    return start == data.endIndex
  }

  private static func encode(_ data: Data, plainText: Bool) -> Data? {
    let limit = plainText ? data.count / 2 : budget
    // Long-lived text frames use anonymous pages. Append one frame at a time
    // so there is no second multi-MiB staging allocation left after eviction.
    let output = plainText ? try? LargeImageBuffer(limit) : nil
    guard !plainText || output != nil else { return nil }
    return data.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Data? in
      let input = src.bindMemory(to: UInt8.self).baseAddress!
      // Growing a multi-MiB Data frame by frame leaves large allocations
      // resident after history eviction. Bound scratch space to one export.
      var out = Data()
      out.reserveCapacity(plainText ? stride : min(data.count, budget))
      var buffer = [UInt8](repeating: 0, count: stride + 4096)
      var offset = 0
      while offset < src.count {
        var end = min(offset + stride, src.count)
        if plainText {
          guard let boundary = ClipPayload.blockEnd(src, start: offset) else { return nil }
          end = boundary
        } else if end < src.count {
          while end > offset && src[end-1] != 9 && src[end-1] != 10 && src[end-1] != 13 { end -= 1 }
          guard end - offset >= stride / 2 else { return nil }
        }
        let length = end - offset
        let block = UnsafeBufferPointer(start: input + offset, count: length)
        guard String(validating: block, as: UTF8.self) != nil else { return nil }
        // Prefer fast LZ4 on repeated cells. Use LZFSE for denser numeric
        // columns so they do not evict a whole history of ordinary copies.
        var n = compression_encode_buffer(&buffer, stride + 4096, input + offset, length, nil, COMPRESSION_LZ4_RAW)
        if plainText, offset == 0, n > length * 3 / 4 { return nil }
        let dense = !plainText && n > length / 8
        if dense {
          n = compression_encode_buffer(&buffer, stride + 4096, input + offset, length, nil, COMPRESSION_LZFSE)
        }
        guard n > 0, out.count + n + 8 <= limit else { return nil }
        for value in [length | (dense ? denseFlag : 0), n] {
          withUnsafeBytes(of: UInt32(value).littleEndian) { out.append(contentsOf: $0) }
        }
        out.append(buffer, count: n)
        if let output {
          do { try output.append(out) } catch { return nil }
          out.removeAll(keepingCapacity: true)
        }
        offset = end
      }
      if let output { return output.snapshot() }
      guard out.count < data.count else { return nil }
      // Do not keep the scratch capacity for every small compressed entry.
      return out.withUnsafeBytes { Data($0) }
    }
  }

  init?(_ data: Data) {
    guard !data.isEmpty, data.count <= Self.budget else { return nil }
    var spans = [Range<Int>]()
    var offset = 0, size = 0
    while offset < data.count {
      guard offset + 8 <= data.count, spans.count < 1024 else { return nil }
      let (header, n) = data.withUnsafeBytes {
        (Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))),
         Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self))))
      }
      let length = header & ~Self.denseFlag
      offset += 8
      guard (1...Self.stride).contains(length), n > 0, offset + n <= data.count,
        size + length <= Self.maxInput else { return nil }
      spans.append(offset..<(offset + n))
      size += length
      offset += n
    }
    bytes = data
    ranges = spans
    count = size
  }

  func block(_ i: Int) -> Data? {
    let range = ranges[i]
    return bytes.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Data? in
      let header = Int(UInt32(littleEndian: src.loadUnaligned(fromByteOffset: range.lowerBound - 8, as: UInt32.self)))
      let length = header & ~Self.denseFlag
      let codec = header & Self.denseFlag == 0 ? COMPRESSION_LZ4_RAW : COMPRESSION_LZFSE
      var result = Data(count: length + 1)
      let n = result.withUnsafeMutableBytes { dst in
        compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, length + 1,
          src.bindMemory(to: UInt8.self).baseAddress! + range.lowerBound, range.count, nil, codec)
      }
      guard n == length else { return nil }
      result.removeLast()
      return result
    }
  }

  func unpack() -> Data? {
    var result = Data()
    result.reserveCapacity(count)
    for i in ranges.indices {
      guard let chunk = block(i) else { return nil }
      result.append(chunk)
    }
    return result
  }
}

extension Clip {
  var sheetBlocks: SheetBlocks? {
    guard compactText == nil, parts.count == 1 else { return nil }
    return parts[0][SheetBlocks.tag].flatMap(SheetBlocks.init)
  }

  static var launchedBySameExecutable: Bool {
    func path(_ pid: pid_t) -> String? {
      var bytes = [CChar](repeating: 0, count: 4096)
      guard proc_pidpath(pid, &bytes, 4096) > 0 else { return nil }
      return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
    guard let parent = path(getppid()) else { return false }
    return parent == path(getpid())
  }

  // The pasteboard service retains a full copy even after CFRelease. Confine its
  // lifetime to a single request. Never expose a general clipboard-reading CLI.
  static func sheetWorker(_ arguments: [String]) -> Never {
    guard arguments.count == 3, launchedBySameExecutable,
      let version = Int(arguments[2]) else { exit(64) }
    // Only the one-shot reader can time out. Its exit closes the pipe even
    // when the provider stalls inside a synchronous pasteboard call.
    signal(SIGALRM, SIG_DFL)
    alarm(12)
    let board = NSPasteboard(name: .init(arguments[1]))
    guard let parts = payload(board, version: version, sourceID: "com.microsoft.Excel"),
      let data = try? PropertyListEncoder().encode(parts), board.changeCount == version else { exit(1) }
    do { try FileHandle.standardOutput.write(contentsOf: data) } catch { exit(1) }
    exit(0)
  }

  static func isolatedSheet(_ binary: URL, name: String, version: Int) -> [Part]? {
    let child = Process(), pipe = Pipe()
    child.executableURL = binary
    child.arguments = ["--sheet-reader", name, String(version)]
    child.standardOutput = pipe
    do { try child.run() } catch { return nil }
    let data = try? pipe.fileHandleForReading.readToEnd()
    child.waitUntilExit()
    guard child.terminationStatus == 0, let data,
      NSPasteboard(name: .init(name)).changeCount == version else { return nil }
    return try? PropertyListDecoder().decode([Part].self, from: data)
  }
}
