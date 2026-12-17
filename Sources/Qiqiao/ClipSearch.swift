import AppKit
import Compression

// Search data stays in memory and follows the lifetime of the current history.
actor ClipSearch {
  private struct Document {
    let bytes: Data
    let overflow: [LongField]
    let sheet: SheetBlocks?
    func matchesSheet(_ needle: UnsafeRawBufferPointer) -> Bool {
      guard let sheet, !needle.isEmpty else { return false }
      var tail = Data()
      for i in sheet.ranges.indices {
        guard !Task.isCancelled, let data = sheet.block(i) else { return false }
        let value: Data
        if let uppercase = LongField.gridNeedsLowercasing(data) {
          value = uppercase ? LongField.lowercaseASCII(data) : data
        } else if let folded = LongField.normalized(data, file: false) {
          value = folded
        } else { return false }
        if ClipSearch.contains(value, needle) { return true }
        if needle.count > 1 {
          let span = needle.count - 1
          tail.append(value.prefix(span))
          if ClipSearch.contains(tail, needle) { return true }
          tail = Data((value.count < span ? tail : value).suffix(span))
        }
      }
      return false
    }
  }
  // Keep the original Data by reference. A small signature can only reject misses.
  // Every possible hit is verified against the same folded bytes as a short field.
  private struct LongField {
    let data: Data
    let file: Bool
    let direct: Bool
    let asciiOnlyChange: Bool
    let signature: [UInt64]
    let edges: Data
    let packed: Data?
    let byteCount: Int
    static func pack(_ bytes: Data, limit: Int) -> Data? {
      guard limit >= 64 else { return nil }
      var output = Data(count: limit)
      let count = output.withUnsafeMutableBytes { (dest: UnsafeMutableRawBufferPointer) in
        bytes.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
          compression_encode_buffer(
            dest.bindMemory(to: UInt8.self).baseAddress!, limit,
            src.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_LZ4_RAW)
        }
      }
      guard count > 0 else { return nil }
      return Data(output.prefix(count))
    }
    func unpack(_ compressed: Data) -> Data? {
      var result = Data(count: byteCount)
      let count = result.withUnsafeMutableBytes { (dest: UnsafeMutableRawBufferPointer) in
        compressed.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
          compression_decode_buffer(
            dest.bindMemory(to: UInt8.self).baseAddress!, byteCount,
            src.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_LZ4_RAW)
        }
      }
      return count == byteCount ? result : nil
    }
    // Only use after checking the scalar range or comparing the folded bytes.
    static func lowercaseASCII(_ data: Data) -> Data {
      var copy = data
      copy.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) in
        for i in p.indices {
          let byte = p[i]
          p[i] = byte &- 65 <= 25 ? byte &+ 32 : byte
        }
      }
      return copy
    }
    static func normalized(_ data: Data, file: Bool) -> Data? {
      guard var text = String(data: data, encoding: .utf8) else { return nil }
      if file, let decoded = text.removingPercentEncoding, decoded != text {
        text += "\0" + decoded
      }
      return Data(ClipSearch.fold(text).utf8)
    }
    static func hash(_ p: UnsafeRawBufferPointer, _ i: Int) -> Int {
      let value = (Int(p[i]) << 16) | (Int(p[i + 1]) << 8) | Int(p[i + 2])
      return Int((UInt32(value) &* 2_654_435_761) >> 20)
    }
    // Product codes among Chinese cells are common. In this restricted UTF-8
    // range zh_CN folding changes only A-Z. Any other scalar (including combining
    // marks and full-width forms) needs the full Unicode path for the entire field.
    static func gridNeedsLowercasing(_ data: Data) -> Bool? {
      data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool? in
        var found = false
        var i = 0
        while i < bytes.count {
          let first = bytes[i]
          if first < 128 {
            if first &- 65 <= 25 { found = true }
            i += 1
          } else {
            // U+4E00 ... U+9FFF, including both continuation-byte checks.
            guard (0xe4...0xe9).contains(first), i + 2 < bytes.count,
              bytes[i + 1] & 0xc0 == 0x80, bytes[i + 2] & 0xc0 == 0x80,
              first != 0xe4 || bytes[i + 1] >= 0xb8 else { return nil }
            i += 3
          }
        }
        return found
      }
    }
    init?(_ data: Data, file: Bool) {
      // Search large tables in place. File URLs still need percent decoding.
      if !file, data.count >= 256 * 1024, let uppercase = Self.gridNeedsLowercasing(data) {
        self.data = data
        self.file = file
        direct = !uppercase
        byteCount = data.count
        packed = nil
        asciiOnlyChange = uppercase
        signature = []
        let ends = data.prefix(128) + data.suffix(128)
        edges = uppercase ? Self.lowercaseASCII(ends) : ends
        return
      }
      guard let bytes = Self.normalized(data, file: file) else { return nil }
      self.data = data
      self.file = file
      direct = bytes == data
      byteCount = bytes.count
      // Cache only when the normalized representation fits in 1/8 of the input.
      packed = direct || bytes.isEmpty ? nil : Self.pack(bytes, limit: data.count / 8)
      asciiOnlyChange =
        !direct && packed == nil && data.count == bytes.count && Self.lowercaseASCII(data) == bytes
      // Verify common prefix/suffix hits without decompressing the whole field.
      // Keep the two windows separate so matches cannot bridge the omitted bytes.
      guard data.count >= 4096, bytes.count >= 4096 else {
        edges = Data()
        signature = []
        return
      }
      edges = bytes.prefix(128) + bytes.suffix(128)
      var bits = [UInt64](repeating: 0, count: 68)
      bytes.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
        for i in 0..<p.count {
          let byte = Int(p[i])
          bits[64 + (byte >> 6)] |= 1 << (byte & 63)
          if i >= p.count - 2 { continue }
          if i % 16384 == 0 && Task.isCancelled { return }
          let h = Self.hash(p, i)
          bits[h >> 6] |= 1 << (h & 63)
        }
      }
      signature = bits
    }
    func contains(_ needle: UnsafeRawBufferPointer) -> Bool {
      guard !Task.isCancelled, needle.count <= byteCount else { return false }
      if !signature.isEmpty && needle.count >= 3 {
        for i in 0..<min(needle.count - 2, 32) {
          let h = Self.hash(needle, i)
          if signature[h >> 6] & (1 << (h & 63)) == 0 { return false }
        }
      }
      if !signature.isEmpty && needle.count < 3 {
        for byte in needle where signature[64 + (Int(byte) >> 6)] & (1 << (Int(byte) & 63)) == 0 {
          return false
        }
      }
      if needle.count <= 128 && !edges.isEmpty {
        let hit = edges.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
          guard let start = p.baseAddress, let value = needle.baseAddress else { return false }
          return memmem(start, 128, value, needle.count) != nil
            || memmem(start + 128, 128, value, needle.count) != nil
        }
        if hit { return true }
      }
      if direct { return ClipSearch.contains(data, needle) }
      if asciiOnlyChange { return ClipSearch.contains(Self.lowercaseASCII(data), needle) }
      if let packed, let bytes = unpack(packed) { return ClipSearch.contains(bytes, needle) }
      guard let bytes = Self.normalized(data, file: file) else { return false }
      return ClipSearch.contains(bytes, needle)
    }
  }
  private static func contains(_ bytes: Data, _ needle: UnsafeRawBufferPointer) -> Bool {
    bytes.withUnsafeBytes { (haystack: UnsafeRawBufferPointer) in
      guard haystack.count >= needle.count, let start = haystack.baseAddress,
        let value = needle.baseAddress
      else { return false }
      return memmem(start, haystack.count, value, needle.count) != nil
    }
  }
  private struct Snapshot {
    var rows: [Document] = []
    var sources: [String] = []
    var browse: Matches?
    var oldest = Date.distantFuture
    var newest = Date.distantPast
    func covers(_ bounds: Range<Date>?) -> Bool {
      guard let bounds else { return true }
      return bounds.contains(oldest) && bounds.contains(newest)
    }
  }
  private var eviction: Task<Void, Never>?
  private var ordered = Snapshot()
  // Keep only successful, short folded keys and their unfiltered positions.
  // Positions follow the immutable generation, never a particular view's filters.
  private struct Matches {
    let key: Data
    // Stable pinned-first order also works for every narrower prefix or filter.
    let offsets: [Int]
    let pinned: Int
  }
  private var recent: [Matches] = []
  private var imageTexts: [UUID: String] = [:]
  private var version: Int?
  private var latest = -1

  func updateImageTexts(_ texts: [UUID: String], generation: Int) {
    guard generation >= latest else { return }
    guard imageTexts != texts else { return }
    imageTexts = texts
    recent.removeAll()
    version = nil
  }
  private static func fold(_ text: String) -> String {
    text.folding(
      options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
      locale: Locale(identifier: "zh_CN"))
  }
  // Preserve the complete Chinese phrase (including polyphonic words).
  // Only split a space-delimited ASCII suffix. Punctuation, mixed scripts,
  // adjacent digits and combining marks still use full-field transliteration.
  private static func phoneticWords(_ field: String, forms: inout [String: String]) -> String? {
    var phrase = field
    var suffix = ""
    if let space = field.firstIndex(of: " "), space != field.startIndex {
      let tail = field[space...]
      if tail.utf8.allSatisfy({ $0 == 32 || $0 &- 48 < 10 || ($0 | 32) &- 97 < 26 }) {
        phrase = String(field[..<space])
        suffix = tail.lowercased()
      }
    }
    if let cached = forms[phrase] { return cached + suffix }
    guard let latin = phrase.applyingTransform(.mandarinToLatin, reverse: false) else { return nil }
    let words = fold(latin)
    if forms.count < 256 && phrase.utf8.count <= 512 && words.utf8.count <= 1024 {
      forms[phrase] = words
    }
    return words + suffix
  }
  private static func document(
    _ clip: Clip, imageText: String?, forms: inout [String: String]
  ) -> Document {
    var fields = [clip.title, clip.source]
    if let name = clip.nickname { fields.append(name) }
    if let imageText, !imageText.isEmpty {
      fields.append(String(imageText.prefix(4096)))
    }
    var available = 4096
    var overflow = [LongField]()
    for part in clip.parts {
      for type in [NSPasteboard.PasteboardType.string, .URL, .fileURL] {
        guard let data = part[type.rawValue] else { continue }
        guard data.count <= available else {
          if Task.isCancelled { break }
          if let field = LongField(data, file: type == .fileURL) { overflow.append(field) }
          continue
        }
        guard let value = String(data: data, encoding: .utf8) else {
          continue
        }
        if !fields.contains(value) {
          available -= data.count
          fields.append(value)
        }
        if type == .fileURL, let decoded = value.removingPercentEncoding, decoded != value,
          !fields.contains(decoded)
        {
          fields.append(decoded)
        }
      }
    }
    var search = fold(fields.joined(separator: "\0"))
    if search.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }) {
      // Transform fields separately to avoid bridging consecutive pasteboard items.
      for field in fields
      where field.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }) {
        guard let latin = phoneticWords(field, forms: &forms) else { continue }
        let words = latin.split(whereSeparator: { $0.isWhitespace })
        search += "\0" + words.joined() + "\0" + String(words.compactMap(\.first))
      }
    }
    return Document(bytes: Data(search.utf8), overflow: overflow, sheet: clip.sheetBlocks)
  }
  // All callers for a given history generation join one build. A newer generation
  // cancels its predecessor; only a complete, current snapshot can be published.
  private var building: Task<Snapshot?, Never>?

  // Reuse the existing buffer for all-pinned and all-ordinary result sets.
  private static func orderedOffsets(_ pinned: [Int], _ ordinary: [Int]) -> [Int] {
    if pinned.isEmpty { return ordinary }
    if ordinary.isEmpty { return pinned }
    return pinned + ordinary
  }

  // Concurrent Mandarin transforms slow down histories with unique Chinese
  // phrases. Keep a single background pass with a bounded per-build cache.
  @concurrent private static func build(
    _ entries: [Clip], imageTexts: [UUID: String]
  ) async -> Snapshot? {
    var rows = [Document]()
    rows.reserveCapacity(entries.count)
    var forms: [String: String] = [:]
    for clip in entries {
      guard !Task.isCancelled else { return nil }
      let ocr = imageTexts[clip.id]
      rows.append(autoreleasepool { document(clip, imageText: ocr, forms: &forms) })
    }
    guard !Task.isCancelled, rows.count == entries.count else { return nil }
    var result = Snapshot(rows: rows, sources: Set(entries.lazy.map(\.source)).sorted())
    if entries.count <= 10_000 {
      var pinned = [Int]()
      var ordinary = [Int]()
      if entries.first?.pinned == false { ordinary.reserveCapacity(entries.count) }
      for i in entries.indices {
        if i % 64 == 0 && Task.isCancelled { return nil }
        let date = entries[i].created
        guard date.timeIntervalSinceReferenceDate.isFinite else { return result }
        result.oldest = min(result.oldest, date)
        result.newest = max(result.newest, date)
        if entries[i].pinned { pinned.append(i) } else { ordinary.append(i) }
      }
      result.browse = Matches(key: Data(), offsets: orderedOffsets(pinned, ordinary), pinned: pinned.count)
    }
    return result
  }

  // Browsing needs no text index. Drop old search bytes on a history change
  // without retaining (or transliterating) the new clipboard in a background task.
  func invalidate(before generation: Int) {
    guard generation > latest else { return }
    latest = generation
    building?.cancel()
    building = nil
    version = nil
    ordered = Snapshot()
    eviction?.cancel()
    eviction = nil
    recent = []
  }

  func prepare(_ entries: [Clip], generation: Int) async {
    guard !Task.isCancelled, generation >= latest, generation != version else { return }
    if generation != latest || building == nil {
      building?.cancel()
      latest = generation
      version = nil
      ordered = Snapshot()
      recent.removeAll()
      eviction?.cancel()
      eviction = nil
      let snapshotTexts = imageTexts
      building = Task { await Self.build(entries, imageTexts: snapshotTexts) }
    }
    guard let result = await building?.value, latest == generation, version != generation else {
      return
    }
    building = nil
    ordered = result
    version = generation
    scheduleEviction()
  }

  // The history owns the originals. Keep only the ordered search snapshot
  // during typing, then release both it and the prefix results in one pass.
  private func scheduleEviction() {
    eviction?.cancel()
    eviction = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(30), tolerance: .seconds(2)) }
      catch { return }
      guard !Task.isCancelled else { return }
      await self?.discardIndex()
    }
  }

  func discardIndex() {
    guard !Task.isCancelled else { return }
    eviction?.cancel()
    eviction = nil
    ordered = Snapshot()
    recent = []
    version = nil
  }

  private func snapshot(_ entries: [Clip], generation: Int, key: Data) async -> (
    Snapshot, Matches?
  )? {
    await prepare(entries, generation: generation)
    guard !Task.isCancelled, version == generation, ordered.rows.count == entries.count else {
      return nil
    }
    // Compare the actual folded bytes: a new keystroke can change Unicode folding.
    let prefix = recent.lazy.filter { key.starts(with: $0.key) }.max { $0.key.count < $1.key.count }
    return (ordered, prefix)
  }

  private func browsing(generation: Int, count: Int) -> Snapshot? {
    guard version == generation, ordered.rows.count == count else { return nil }
    return ordered
  }

  private func finish(generation: Int, key: Data, matches: [Int], pinned: Int) -> Bool {
    guard !Task.isCancelled, generation >= latest else { return false }
    if version == generation, !key.isEmpty { scheduleEviction() }
    if version == generation, !matches.isEmpty, !recent.contains(where: { $0.key == key }) {
      if recent.count == 12 { recent.removeFirst() }
      recent.append(Matches(key: key, offsets: matches, pinned: pinned))
    }
    return true
  }

  // Browsing with no query must not queue behind cold transliteration.
  @concurrent func page(_ request: ClipRequest, entries: [Clip]) async -> ClipPage? {
    guard !Task.isCancelled else { return nil }
    let key = Data(Self.fold(request.text).utf8)
    let index: Snapshot?
    let prefix: Matches?
    if key.isEmpty {
      index = await browsing(generation: request.generation, count: entries.count)
      prefix = index?.browse
    } else {
      guard let result = await snapshot(entries, generation: request.generation, key: key) else {
        return nil
      }
      (index, prefix) = result
    }
    let exact = prefix?.key == key
    let requiresMatch = !key.isEmpty && !exact
    let remember = requiresMatch && key.count <= 128 && entries.count <= 10_000
    let count = prefix?.offsets.count ?? entries.count
    let criteria = request.criteria
    let bounds = criteria.age.bounds(now: request.day, calendar: request.calendar)
    let unrestricted =
      !criteria.starred && criteria.kind == .all && criteria.source == nil && criteria.boardID == nil
      && (bounds == nil || (index?.browse != nil && index?.covers(bounds) == true))
    if exact, let prefix, let index, unrestricted {
      guard !Task.isCancelled else { return nil }
      let offsets = criteria.pinned ? Array(prefix.offsets.prefix(prefix.pinned)) : prefix.offsets
      guard await finish(generation: request.generation, key: key, matches: [], pinned: 0),
        !Task.isCancelled
      else { return nil }
      return ClipPage(
        request: request, offsets: offsets,
        removable: criteria.pinned ? 0 : offsets.count - prefix.pinned, sources: index.sources)
    }
    let unfiltered = unrestricted && !criteria.pinned
    var matchedPinned = [Int]()
    var matchedOrdinary = [Int]()
    var pinned = [Int]()
    var ordinary = [Int]()
    if unfiltered && entries.first?.pinned == false { ordinary.reserveCapacity(count) }
    var sources = Set<String>()
    // A generation has a single immutable row order. Search bytes before loading
    // larger clipboard payloads or parsing URLs for type filters.
    let searchRows = requiresMatch ? index?.rows : nil
    let needsSources = index == nil
    key.withUnsafeBytes { (needle: UnsafeRawBufferPointer) in
      for position in 0..<count {
        if position % 64 == 0 && Task.isCancelled { return }
        let i = prefix?.offsets[position] ?? position
        if let searchRows {
          let doc = searchRows[i]
          guard
            Self.contains(doc.bytes, needle)
              || doc.overflow.contains(where: { $0.contains(needle) }) || doc.matchesSheet(needle)
          else { continue }
          if remember && !unfiltered {
            if entries[i].pinned { matchedPinned.append(i) } else { matchedOrdinary.append(i) }
          }
        } else if needsSources {
          sources.insert(entries[i].source)
        }
        guard unfiltered || criteria.accepts(entries[i], during: bounds) else { continue }
        if entries[i].pinned { pinned.append(i) } else { ordinary.append(i) }
      }
    }
    // An empty query bypasses preparation. Reject stale rows here as well as
    // after longer scans that may have overlapped a newer history generation.
    guard !Task.isCancelled else { return nil }
    let offsets = Self.orderedOffsets(pinned, ordinary)
    let matches = remember ? (unfiltered ? offsets : Self.orderedOffsets(matchedPinned, matchedOrdinary)) : []
    guard
      await finish(
        generation: request.generation, key: key, matches: matches,
        pinned: unfiltered ? pinned.count : matchedPinned.count),
      !Task.isCancelled
    else { return nil }
    return ClipPage(
      request: request, offsets: offsets,
      removable: ordinary.count, sources: index?.sources ?? sources.sorted())
  }
}

struct ClipRequest: Equatable, Sendable {
  let generation: Int
  let text: String
  let criteria: ClipFilter
  let calendar: Calendar
  let clockRevision: Int
  let day: Date
  init(
    generation: Int, text: String, criteria: ClipFilter = ClipFilter(), now: Date = Date(),
    calendar: Calendar = .current, clockRevision: Int = 0
  ) {
    self.clockRevision = clockRevision
    self.generation = generation
    self.text = text
    self.criteria = criteria
    self.calendar = calendar
    day = calendar.startOfDay(for: now)
  }
}

// Keep only positions, never a second copy of removed clipboard payloads in panel state.
struct ClipPage: Sendable {
  let request: ClipRequest
  let offsets: [Int]
  let removable: Int
  let sources: [String]

  func rows(for current: ClipRequest, entries: [Clip]) -> ClipRows {
    guard current == request else { return ClipRows() }
    return ClipRows(entries: entries, offsets: offsets)
  }
}

struct ClipRows: RandomAccessCollection {
  let entries: [Clip]
  let offsets: [Int]
  init(entries: [Clip] = [], offsets: [Int] = []) {
    self.entries = entries
    self.offsets = offsets
  }
  var startIndex: Int { 0 }
  var endIndex: Int { offsets.count }
  subscript(index: Int) -> Clip { entries[offsets[index]] }
}
