import AppKit
import Compression

// Search data stays in memory and follows the lifetime of the current history.
actor ClipSearch {
  private struct Document {
    let bytes: Data
    let overflow: [LongField]
    let sheet: SheetBlocks?
    func matches(_ needle: UnsafeRawBufferPointer) -> Bool {
      ClipSearch.contains(bytes, needle)
        || overflow.contains(where: { $0.contains(needle) }) || matchesSheet(needle)
    }
    private func matchesSheet(_ needle: UnsafeRawBufferPointer) -> Bool {
      guard let sheet else { return false }
      return ClipSearch.matches(needle, blocks: sheet.ranges.count) { index in
        sheet.block(index).flatMap(LongField.foldBlock)
      }
    }
  }
  // A match can span more than two blocks when the query is very long.
  private static func matches(_ needle: UnsafeRawBufferPointer, blocks: Int, load: (Int) -> Data?) -> Bool {
    guard !needle.isEmpty else { return false }
    var tail = Data()
    for i in 0..<blocks {
      guard !Task.isCancelled, let value = load(i) else { return false }
      if contains(value, needle) { return true }
      if needle.count > 1 {
        let span = needle.count - 1
        tail.append(value.prefix(span))
        if contains(tail, needle) { return true }
        tail = Data((value.count < span ? tail : value).suffix(span))
      }
    }
    return false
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
    private struct Block {
      let range: Range<Int>
      let direct: Bool
      let packed: Data?
      let byteCount: Int
    }
    private var blocks: [Block] = []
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
      // Retaining a Data slice also retains the entire compression buffer.
      return output.withUnsafeBytes { Data($0.prefix(count)) }
    }
    static func unpack(_ compressed: Data, byteCount: Int) -> Data? {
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
    // Only fields proved to need ASCII case folding reach this path. Fold
    // overlapping windows so a middle or negative match in a large spreadsheet
    // does not allocate a second copy of the entire pasteboard payload.
    static func containsLowercased(_ data: Data, _ needle: UnsafeRawBufferPointer) -> Bool {
      guard !needle.isEmpty, needle.count <= data.count, let key = needle.baseAddress else { return false }
      let capacity = min(data.count, max(64 * 1024, needle.count * 2))
      return data.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: capacity) { scratch in
          guard let bytes = scratch.baseAddress, let base = source.bindMemory(to: UInt8.self).baseAddress else { return false }
          var start = 0
          while !Task.isCancelled {
            let length = min(capacity, source.count - start)
            let row = base + start
            for i in 0..<length {
              let byte = row[i]
              bytes[i] = byte &- 65 <= 25 ? byte &+ 32 : byte
            }
            if memmem(bytes, length, key, needle.count) != nil { return true }
            if start + length == source.count { break }
            start += length - needle.count + 1
          }
          return false
        }
      }
    }
    static func normalized(_ data: Data, file: Bool) -> Data? {
      guard var text = String(data: data, encoding: .utf8) else { return nil }
      if file, let decoded = text.removingPercentEncoding, decoded != text {
        text += "\0" + decoded
      }
      return Data(ClipSearch.fold(text).utf8)
    }
    static func foldBlock(_ bytes: Data) -> Data? {
      if let upper = gridNeedsLowercasing(bytes) { return upper ? lowercaseASCII(bytes) : bytes }
      return normalized(bytes, file: false)
    }
    // A single accented cell used to send an entire 16 MiB table through
    // Unicode conversion at once. Split only at cell breaks or inside ASCII
    // or Han runs, never between a base and a combining mark. Keep the old
    // whole-field path if no such boundary is available.
    private static func sections(_ data: Data) -> [Block]? {
      var start = data.startIndex
      var result = [Block]()
      while start < data.endIndex {
        guard let boundary = data.withUnsafeBytes({
          ClipPayload.blockEnd($0, start: start - data.startIndex)
        }) else { return nil }
        let end = data.startIndex + boundary
        let range = start..<end
        guard !Task.isCancelled, let folded = foldBlock(data[range]) else { return nil }
        let direct = folded == data[range]
        let packed = direct || folded.isEmpty ? nil : pack(folded, limit: range.count / 8)
        result.append(Block(range: range, direct: direct, packed: packed, byteCount: folded.count))
        start = end
      }
      return result
    }
    static func hash(_ p: UnsafeRawBufferPointer, _ i: Int) -> Int {
      let value = (Int(p[i]) << 16) | (Int(p[i + 1]) << 8) | Int(p[i + 2])
      return Int((UInt32(value) &* 2_654_435_761) >> 20)
    }
    // Product codes among Chinese cells are common. In this restricted UTF-8
    // range zh_CN folding changes only A-Z. Any other scalar (including combining
    // marks and full-width forms) needs the Unicode path for that block.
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
            guard i + 2 < bytes.count, ClipPayload.isHan(first, bytes[i + 1], bytes[i + 2]) else { return nil }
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
      if !file, data.count >= 256 * 1024, let sections = Self.sections(data) {
        self.data = data
        self.file = file
        blocks = sections
        byteCount = sections.reduce(0) { $0 + $1.byteCount }
        direct = false
        asciiOnlyChange = false
        packed = nil
        signature = []
        edges = Data()
        return
      }
      guard !Task.isCancelled, let bytes = Self.normalized(data, file: file) else { return nil }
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
      if !blocks.isEmpty {
        return ClipSearch.matches(needle, blocks: blocks.count) { i in
          let block = blocks[i]
          if block.direct { return data[block.range] }
          if let packed = block.packed, let bytes = Self.unpack(packed, byteCount: block.byteCount) { return bytes }
          return Self.foldBlock(data[block.range])
        }
      }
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
      if asciiOnlyChange { return Self.containsLowercased(data, needle) }
      if let packed, let bytes = Self.unpack(packed, byteCount: byteCount) { return ClipSearch.contains(bytes, needle) }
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
    // The entry array shares the history's immutable storage. During an update
    // only unchanged documents survive. A nil slot is built on the next search.
    var entries: [Clip] = []
    var rows: [Document?] = []
    var texts: [UUID: String] = [:]
    var phonetic = false
    var sources: [String] = []
    var browse: Matches?
    var oldest = Date.distantFuture
    var newest = Date.distantPast
    func covers(_ bounds: Range<Date>?) -> Bool {
      guard let bounds else { return true }
      return bounds.contains(oldest) && bounds.contains(newest)
    }

    func retaining(_ live: [Clip], imageTexts: [UUID: String]) -> Snapshot {
      guard !live.isEmpty, !rows.isEmpty else { return Snapshot() }
      // A normal copy shifts the existing rows by one. Only pay for the
      // UUID map on a reorder, excluding the new front row.
      var positions: [UUID: Int]?
      func oldPosition(_ id: UUID, near i: Int) -> Int? {
        if i < entries.count, entries[i].id == id { return i }
        if i > 0, i <= entries.count, entries[i - 1].id == id { return i - 1 }
        if i == 0, live.count > 1, live[1].id == entries.first?.id { return nil }
        if positions == nil {
          var lookup = [UUID: Int](minimumCapacity: entries.count)
          for j in entries.indices { lookup[entries[j].id] = j }
          positions = lookup
        }
        return positions?[id]
      }
      var kept = [Document?]()
      kept.reserveCapacity(live.count)
      let checkText = !texts.isEmpty || !imageTexts.isEmpty
      for (position, clip) in live.enumerated() {
        // A relink may keep both ID and date. Compare all searchable inputs,
        // including OCR and names, but never carry pin order or filter results.
        if let i = oldPosition(clip.id, near: position), entries[i].title == clip.title,
          entries[i].source == clip.source, entries[i].nickname == clip.nickname,
          entries[i].contentKey == clip.contentKey, !checkText || texts[clip.id] == imageTexts[clip.id] {
          kept.append(rows[i])
        } else {
          kept.append(nil)
        }
      }
      return Snapshot(entries: live, rows: kept, texts: imageTexts, phonetic: phonetic)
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
  private var textGeneration = -1
  private var version: Int?
  private var latest = -1

  // Publish the OCR view and the matching history as a single actor operation.
  func replaceHistory(_ entries: [Clip], generation: Int, texts: [UUID: String]) {
    guard generation >= latest, generation >= textGeneration, !Task.isCancelled else { return }
    if generation == latest {
      updateImageTexts(texts, generation: generation)
    } else {
      textGeneration = generation
      imageTexts = texts
      invalidate(before: generation, keeping: entries)
    }
  }

  func updateImageTexts(_ texts: [UUID: String], generation: Int) {
    guard generation >= latest, generation >= textGeneration else { return }
    textGeneration = generation
    guard imageTexts != texts else { return }
    imageTexts = texts
    // An OCR batch can arrive while an earlier build is suspended.
    cancelBuild()
    ordered = ordered.retaining(ordered.entries, imageTexts: texts)
    version = nil
    recent = []
  }
  private static func fold(_ text: String) -> String {
    text.folding(
      options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
      locale: Locale(identifier: "zh_CN"))
  }
  private struct Spellings {
    var repeated: [String: Data] = [:]
    var prefixes: [String: String] = [:]
    var numbered = NumberedPhrases()

    mutating func latin(_ field: String) -> String? {
      func convert(_ phrase: String) -> String? {
        phrase.applyingTransform(.mandarinToLatin, reverse: false).map(ClipSearch.fold)
      }
      // Preserve the shared Chinese phrase in labels like “项目记录 report A”.
      if let space = field.firstIndex(of: " "), space != field.startIndex {
        let tail = field[space...]
        if tail.utf8.allSatisfy({ $0 == 32 || $0 &- 48 < 10 || ($0 | 32) &- 97 < 26 }) {
          let phrase = String(field[..<space])
          if let cached = prefixes[phrase] { return cached + tail.lowercased() }
          guard let value = numbered.transform(phrase, using: convert) else { return nil }
          if prefixes.count < 128 && phrase.utf8.count <= 512 && value.utf8.count <= 1024 {
            prefixes[phrase] = value
          }
          return value + tail.lowercased()
        }
      }
      return numbered.transform(field, using: convert)
    }

    mutating func words(_ field: String) -> Data? {
      if let cached = repeated[field] { return cached }
      guard field.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }),
        let latin = latin(field) else { return nil }
      let spelling: Data
      if latin.utf8.allSatisfy({ $0 < 128 }) {
        // The common, folded pinyin case needs only a single byte scan.
        var full: [UInt8] = [0], initials: [UInt8] = [0]
        full.reserveCapacity(latin.utf8.count + 2)
        var first = true
        for byte in latin.utf8 {
          if byte == 32 || (9...13).contains(byte) { first = true; continue }
          if first { initials.append(byte); first = false }
          full.append(byte)
        }
        full.append(contentsOf: initials)
        spelling = Data(full)
      } else {
        let words = latin.split(whereSeparator: { $0.isWhitespace })
        spelling = Data(("\0" + words.joined() + "\0" + String(words.compactMap(\.first))).utf8)
      }
      if repeated.count < 256 && field.utf8.count <= 512 && spelling.count <= 1024 {
        repeated[field] = spelling
      }
      return spelling
    }
  }
  private static func document(
    _ clip: Clip, imageText: String?, phonetic: Bool, forms: inout Spellings,
    literal: Document? = nil
  ) -> Document {
    // A short text-only record often contains its entire title as its only
    // payload. Fold its bytes in place when they consist solely of ASCII and
    // basic Han. All other records still pass through Unicode normalization.
    if imageText == nil, clip.nickname == nil, clip.compactText == nil, clip.parts.count == 1,
      let part = clip.parts.first, part.count == 1,
      let body = part[NSPasteboard.PasteboardType.string.rawValue], body.count <= 4096,
      body.elementsEqual(clip.title.utf8)
    {
      var bytes = literal?.bytes ?? body
      if literal == nil {
        bytes.append(0)
        bytes.append(contentsOf: clip.source.utf8)
      }
      if let upper = literal == nil ? LongField.gridNeedsLowercasing(bytes) : false {
        if upper { bytes = LongField.lowercaseASCII(bytes) }
        if phonetic {
          if let title = forms.words(clip.title) { bytes.append(title) }
          if let source = forms.words(clip.source) { bytes.append(source) }
        }
        return Document(bytes: bytes, overflow: [], sheet: nil)
      }
    }
    var fields = [clip.title, clip.source]
    if let name = clip.nickname { fields.append(name) }
    if let imageText, !imageText.isEmpty {
      fields.append(String(imageText.prefix(4096)))
    }
    var available = 4096
    var overflow = [LongField]()
    for part in (clip.compactText == nil ? clip.parts : []) {
      for type in [NSPasteboard.PasteboardType.string, .URL, .fileURL] {
        guard let data = part[type.rawValue] else { continue }
        guard data.count <= available else {
          if Task.isCancelled { break }
          if literal == nil, let field = LongField(data, file: type == .fileURL) { overflow.append(field) }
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
    var search = literal?.bytes ?? Data(fold(fields.joined(separator: "\0")).utf8)
    if phonetic {
      // Transform fields separately to avoid bridging consecutive pasteboard items.
      for field in fields {
        if let spelling = forms.words(field) { search.append(spelling) }
      }
    }
    return Document(bytes: search, overflow: literal?.overflow ?? overflow,
                    sheet: literal?.sheet ?? clip.compactText ?? clip.sheetBlocks)
  }
  // All callers for a given history generation join one build. A newer generation
  // cancels its predecessor; only a complete, current snapshot can be published.
  private var building: Task<Snapshot?, Never>?
  private var buildRevision = 0
  private func cancelBuild() {
    building?.cancel()
    building = nil
    buildRevision &+= 1
  }

  // Reuse the existing buffer for all-pinned and all-ordinary result sets.
  private static func orderedOffsets(_ pinned: [Int], _ ordinary: [Int]) -> [Int] {
    if pinned.isEmpty { return ordinary }
    if ordinary.isEmpty { return pinned }
    return pinned + ordinary
  }

  // For an unusually slow cold search, find the first actionable rows in
  // display order. Only publish a contiguous prefix of the eventual results.
  // No approximate matches, partial cache entries or batch operations.
  @concurrent static func firstMatches(
    _ request: ClipRequest, entries: [Clip], texts: [UUID: String], newestFirst: Bool
  ) async -> ClipPage? {
    guard !Task.isCancelled, !request.text.isEmpty else { return nil }
    let key = Data(fold(request.text).utf8)
    guard !key.isEmpty else { return nil }
    let criteria = request.criteria
    let bounds = criteria.age.bounds(now: request.day, calendar: request.calendar)
    let phonetic = request.needsSpellings
    var forms = Spellings()
    var results: [Int] = []
    let deadline = ContinuousClock.now + .milliseconds(45)
    key.withUnsafeBytes { (needle: UnsafeRawBufferPointer) in
      // Management groups favorites first. The picker uses recency except
      // when showing a board or favorites, which already consist of pins.
      let groups: [Bool?] = newestFirst ? [nil] : [true, false]
      var inspected = 0
      for pinned in groups {
        for i in entries.indices {
          if let pinned, entries[i].pinned != pinned { continue }
          guard !Task.isCancelled, inspected < 256, ContinuousClock.now < deadline else { return }
          inspected += 1
          let clip = entries[i]
          guard criteria.accepts(clip, during: bounds) else { continue }
          let found = autoreleasepool {
            document(clip, imageText: texts[clip.id], phonetic: phonetic, forms: &forms).matches(needle)
          }
          if found { results.append(i) }
          if results.count == 12 { return }
        }
      }
    }
    guard !Task.isCancelled, !results.isEmpty else { return nil }
    return ClipPage(request: request, offsets: results, removable: 0,
                    sources: Set(entries.lazy.map(\.source)).sorted(), complete: false)
  }

  // Concurrent Mandarin transforms slow down histories with unique Chinese
  // phrases. Keep a single background pass with a bounded per-build cache.
  @concurrent private static func build(
    _ entries: [Clip], imageTexts: [UUID: String], reused: [Document?],
    phonetic: Bool, addingSpellings: Bool
  ) async -> Snapshot? {
    var rows = reused.isEmpty ? [Document?](repeating: nil, count: entries.count) : reused
    var forms = Spellings()
    for i in entries.indices where addingSpellings || rows[i] == nil {
      guard !Task.isCancelled else { return nil }
      let clip = entries[i]
      let ocr = imageTexts[clip.id]
      let literal = rows[i]
      rows[i] = autoreleasepool {
        document(clip, imageText: ocr, phonetic: phonetic, forms: &forms, literal: literal)
      }
    }
    guard !Task.isCancelled, rows.count == entries.count else { return nil }
    var result = Snapshot(entries: entries, rows: rows, texts: imageTexts, phonetic: phonetic,
                          sources: Set(entries.lazy.map(\.source)).sorted())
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

  // Preserve a warm index for at most its remaining idle lifetime. Copying
  // alone neither starts transliteration nor renews the eviction timer.
  func invalidate(before generation: Int, keeping entries: [Clip] = []) {
    guard generation > latest else { return }
    latest = generation
    cancelBuild()
    version = nil
    ordered = ordered.retaining(entries, imageTexts: imageTexts)
    recent = []
  }

  func prepare(_ entries: [Clip], generation: Int, phonetic: Bool = true) async {
    guard !Task.isCancelled, generation >= latest,
      generation != version || (phonetic && !ordered.phonetic) else { return }
    if generation != latest || building == nil {
      cancelBuild()
      // If the view won the race with history invalidation, reconcile here.
      if generation != latest || ordered.rows.count != entries.count {
        ordered = ordered.retaining(entries, imageTexts: imageTexts)
      }
      latest = generation
      if generation != version {
        version = nil
        recent.removeAll()
      }
      // A rebuild may be cancelled by the next copy before it publishes.
      // Keep an expiry for any documents that are still available meanwhile.
      if eviction != nil { scheduleEviction() }
      let snapshotTexts = imageTexts
      // A long first pinyin build must not block the user switching to Han
      // midway through IME entry. Publish the exact literal index first.
      // The second pass below extends it, sharing all heavy fields.
      let includePinyin = ordered.phonetic || (phonetic && (version == generation || entries.count <= 256))
      // An initial Han query already paid for literal folding, sheet parsing
      // and large-body signatures. Extend those documents without repeating it.
      let reused = ordered.rows
      let addingSpellings = includePinyin && !ordered.phonetic && !reused.isEmpty
      building = Task {
        await Self.build(entries, imageTexts: snapshotTexts, reused: reused,
                         phonetic: includePinyin, addingSpellings: addingSpellings)
      }
    }
    let revision = buildRevision
    if let result = await building?.value, revision == buildRevision,
      latest == generation, building != nil
    {
      building = nil
      ordered = result
      version = generation
      scheduleEviction()
    }
    // Latin callers may have started or joined the shared literal pass.
    if version == generation, phonetic, !ordered.phonetic, !Task.isCancelled {
      await prepare(entries, generation: generation, phonetic: true)
    }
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
    cancelBuild()
    eviction?.cancel()
    eviction = nil
    ordered = Snapshot()
    recent = []
    version = nil
  }

  private func snapshot(_ entries: [Clip], generation: Int, key: Data, phonetic: Bool) async -> (
    Snapshot, Matches?
  )? {
    await prepare(entries, generation: generation, phonetic: phonetic)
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

  private func finish(
    generation: Int, key: Data, texts: [UUID: String]?, matches: [Int], pinned: Int
  ) -> Bool {
    // An OCR batch may replace texts without changing the row order while
    // the scan is off-actor. Discard those offsets, including exact hits.
    guard !Task.isCancelled, generation >= latest, key.isEmpty || texts == imageTexts else { return false }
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
      guard let result = await snapshot(entries, generation: request.generation, key: key,
                                        phonetic: request.needsSpellings) else {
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
      guard await finish(generation: request.generation, key: key, texts: index.texts, matches: [], pinned: 0),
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
    let complete = key.withUnsafeBytes { (needle: UnsafeRawBufferPointer) -> Bool in
      for position in 0..<count {
        if position % 64 == 0 && Task.isCancelled { return false }
        let i = prefix?.offsets[position] ?? position
        if let searchRows {
          guard let doc = searchRows[i] else { return false }
          guard doc.matches(needle) else { continue }
          if remember && !unfiltered {
            if entries[i].pinned { matchedPinned.append(i) } else { matchedOrdinary.append(i) }
          }
        } else if needsSources {
          sources.insert(entries[i].source)
        }
        guard unfiltered || criteria.accepts(entries[i], during: bounds) else { continue }
        if entries[i].pinned { pinned.append(i) } else { ordinary.append(i) }
      }
      return true
    }
    // An empty query bypasses preparation. Reject stale rows here as well as
    // after longer scans that may have overlapped a newer history generation.
    guard complete, !Task.isCancelled else { return nil }
    let offsets = Self.orderedOffsets(pinned, ordinary)
    let matches = remember ? (unfiltered ? offsets : Self.orderedOffsets(matchedPinned, matchedOrdinary)) : []
    guard
      await finish(
        generation: request.generation, key: key, texts: index?.texts, matches: matches,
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
  // Defer transliteration until a query can match spellings or initials.
  fileprivate var needsSpellings: Bool {
    !text.unicodeScalars.contains { (0x4e00...0x9fff).contains($0.value) }
  }
  func canPreviewWhileTyping(_ other: Self) -> Bool {
    generation == other.generation && criteria == other.criteria && day == other.day
      && calendar == other.calendar && clockRevision == other.clockRevision
  }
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
  var complete = true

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
