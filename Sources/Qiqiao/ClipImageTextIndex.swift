import AppKit
import ImageIO

enum ClipImageTextSnippet {
  static func fold(_ text: String) -> String {
    text.folding(
      options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
      locale: Locale(identifier: "zh_CN"))
  }

  /// Returns a compact excerpt around the matched query in recognized image text.
  static func excerpt(in text: String, query: String, maxLength: Int = 44) -> String? {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !text.isEmpty else { return nil }
    let normalized = text
      .components(separatedBy: .whitespacesAndNewlines)
      .filter { !$0.isEmpty }
      .joined(separator: " ")
    guard !normalized.isEmpty else { return nil }
    guard let range = normalized.range(
      of: trimmed,
      options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
      locale: Locale(identifier: "zh_CN")
    ) else { return nil }

    let radius = max(8, (maxLength - trimmed.count) / 2)
    let start = normalized.index(range.lowerBound, offsetBy: -radius, limitedBy: normalized.startIndex)
      ?? normalized.startIndex
    let end = normalized.index(range.upperBound, offsetBy: radius, limitedBy: normalized.endIndex)
      ?? normalized.endIndex
    var result = String(normalized[start..<end])
    if start > normalized.startIndex { result = "…" + result }
    if end < normalized.endIndex { result += "…" }
    return result
  }
}

/// Low-priority on-device OCR index for clipboard image history.
/// Keeps all recognized text strictly in memory and synchronized with live history entries.
actor ClipImageTextIndex {
  private var cache: [UUID: String] = [:]
  private var attempted: Set<UUID> = []
  private var validIDs: Set<UUID> = []
  private var inputs: [UUID: Data] = [:]
  private var revision = 0
  private struct Job {
    let token: UUID
    let data: Data
    let task: Task<Void, Never>
    var waiters: [UUID: CheckedContinuation<String?, Never>] = [:]
  }
  private var jobs: [UUID: Job] = [:]
  private let reader: @Sendable (Data) async -> String?

  init(reader: @escaping @Sendable (Data) async -> String? = { await ClipImageReader.shared.read($0) }) {
    self.reader = reader
  }

  func snapshot() -> [UUID: String] {
    cache
  }

  func text(for id: UUID) -> String? {
    cache[id]
  }

  func reset() {
    revision &+= 1
    prune(keeping: [])
  }

  @discardableResult
  func prune(keeping liveIDs: Set<UUID>) -> [UUID: String] {
    validIDs = liveIDs
    cache = cache.filter { liveIDs.contains($0.key) }
    attempted.formIntersection(liveIDs)
    inputs = inputs.filter { liveIDs.contains($0.key) }
    for id in jobs.keys where !liveIDs.contains(id) { cancelJob(id) }
    return cache
  }

  /// Recognizes text for an image clip. Supports tall screenshots by slicing into overlapping tiles.
  static func recognize(_ data: Data) -> String? {
    guard !data.isEmpty, data.count <= 16 << 20,
      let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      (16...32767).contains(width), (16...65535).contains(height), width <= 160_000_000 / height
    else { return nil }
    if needsTiles(width: width, height: height), let strips = try? PNGStripSource(history: data),
      strips.width == width, strips.height == height
    {
      do {
        var result = TallText(height: height)
        try forEachTile(strips) { result.append($0, top: $1) }
        return result.text
      } catch PNGStripSource.Failure.unsupported {
        // Other PNG layouts still use ImageIO at original depth.
      } catch { return nil }
    }
    guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    return recognizeImage(image)
  }

  static func imageData(for clip: Clip) -> Data? {
    guard clip.compactText == nil, clip.parts.count == 1, let part = clip.parts.first else { return nil }
    return part[NSPasteboard.PasteboardType.png.rawValue]
      ?? part[NSPasteboard.PasteboardType.tiff.rawValue]
  }

  private func cancelJob(_ id: UUID) {
    guard let job = jobs.removeValue(forKey: id) else { return }
    job.task.cancel()
    for waiter in job.waiters.values { waiter.resume(returning: nil) }
  }

  // The first image may survive while the rest of a batch is removed. Wake
  // the old batch immediately without interrupting a shared recognition.
  private func unsubscribe(_ waiter: UUID, from id: UUID) {
    guard let cancelled = jobs[id]?.waiters.removeValue(forKey: waiter) else { return }
    cancelled.resume(returning: nil)
    if !validIDs.contains(id), jobs[id]?.waiters.isEmpty == true { cancelJob(id) }
  }

  private func finish(_ id: UUID, token: UUID, text: String?) {
    guard jobs[id]?.token == token, let job = jobs.removeValue(forKey: id) else { return }
    for waiter in job.waiters.values { waiter.resume(returning: text) }
  }

  // A second sync or an explicit copy can join the recognition already in
  // progress. Never publish an old reply after the payload has been replaced.
  func read(_ clip: Clip) async -> String? {
    guard !Task.isCancelled, let input = Self.imageData(for: clip) else { return nil }
    let id = clip.id, waiter = UUID()
    if inputs[id] == input, let value = cache[id] { return value }
    let value: String? = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard !Task.isCancelled else { continuation.resume(returning: nil); return }
        if jobs[id]?.data != input {
          cancelJob(id)
          let token = UUID()
          let task = Task { [reader, weak self] in
            guard !Task.isCancelled else { return }
            let text = await reader(input)
            await self?.finish(id, token: token, text: text)
          }
          jobs[id] = Job(token: token, data: input, task: task)
        }
        jobs[id]?.waiters[waiter] = continuation
      }
    } onCancel: {
      Task { await self.unsubscribe(waiter, from: id) }
    }
    return Task.isCancelled ? nil : value
  }

  static func tileRows(y: Int, height: Int, total: Int, overlap: Int) -> Range<Double> {
    let inset = Double(overlap / 2) / Double(height)
    return (y == 0 ? 0 : inset)..<(y + height == total ? 1 : 1 - inset)
  }

  // Smaller native-resolution windows reduce Vision's need to rescale fine
  // type. Both the memory and file paths keep an 80 px margin on each seam.
  private static let tileHeight = 1200
  private static let overlap = 160
  private static func needsTiles(width: Int, height: Int) -> Bool {
    height > 2400 && Double(height) / Double(width) > 2.2
  }

  private struct TallText {
    let height: Int
    var lines: [String] = []
    mutating func append(_ tile: CGImage, top: Int) {
      let rows = tileRows(y: top, height: tile.height, total: height, overlap: overlap)
      guard let chunk = try? autoreleasepool(invoking: {
        try ImageReading.words(tile, rows: rows, background: true, layout: .readable)
      }) else { return }
      for raw in chunk.split(separator: "\n") {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !line.isEmpty { lines.append(line) }
      }
    }
    var text: String? { lines.isEmpty ? nil : lines.joined(separator: "\n") }
  }

  // Use the exact same native-size, overlapping OCR windows without decoding
  // an entire long capture. A partial result must not survive a failed trailer.
  static func forEachTile(_ source: PNGStripSource, use: (CGImage, Int) throws -> Void) throws {
    let stride = source.width * 4
    var buffer = Data(count: stride * min(source.height, tileHeight))
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw PNGStripSource.Failure.unsupported }
    var top = 0, row = 0
    try source.readRows(convertedTo: .sRGB) { bytes in
      let offset = (row - top) * stride
      buffer.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
        output[offset..<(offset + stride)].copyBytes(from: bytes)
      }
      row += 1
      guard row - top == tileHeight || row == source.height else { return }
      try autoreleasepool {
        let pixels = buffer.prefix((row - top) * stride)
        guard let provider = CGDataProvider(data: pixels as CFData),
          let tile = CGImage(width: source.width, height: row - top, bitsPerComponent: 8,
            bitsPerPixel: 32, bytesPerRow: stride, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw PNGStripSource.Failure.unsupported }
        try use(tile, top)
      }
      if row < source.height {
        buffer.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
          let base = output.baseAddress!
          _ = memmove(base, base + (tileHeight - overlap) * stride, overlap * stride)
        }
        top = row - overlap
      }
    }
  }

  static func recognizeImage(_ image: CGImage) -> String? {
    let width = image.width
    let height = image.height
    guard width >= 16, height >= 16, width <= 32767, height <= 65535 else { return nil }

    // Slice tall images so Vision does not downsample text into illegibility.
    if needsTiles(width: width, height: height) {
      var result = TallText(height: height)
      var y = 0
      while y < height {
        if Task.isCancelled { return nil }
        let h = min(tileHeight, height - y)
        let rect = CGRect(x: 0, y: y, width: width, height: h)
        if let tile = image.cropping(to: rect) { result.append(tile, top: y) }
        if y + h >= height { break }
        y += tileHeight - overlap
      }
      return result.text
    }

    guard let raw = try? autoreleasepool(invoking: {
      try ImageReading.words(image, background: true, layout: .readable)
    }) else {
      return nil
    }
    let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return cleaned.isEmpty ? nil : cleaned
  }

  /// Incrementally indexes unindexed image clips at low priority, honoring deletion and cancellation.
  func sync(
    entries: [Clip],
    forceRebuild: Bool = false,
    onBatch: @escaping @MainActor ([UUID: String]) -> Void
  ) async -> [UUID: String] {
    guard !Task.isCancelled else { return cache }
    if forceRebuild { reset() }
    revision &+= 1
    let current = revision
    var candidates: [Clip] = []
    var live = Set<UUID>()
    for clip in entries {
      guard let data = Self.imageData(for: clip) else { continue }
      live.insert(clip.id)
      if inputs[clip.id] != data {
        cache[clip.id] = nil
        attempted.remove(clip.id)
        inputs[clip.id] = data
      }
      if !attempted.contains(clip.id) { candidates.append(clip) }
    }
    prune(keeping: live)
    var dirty = false
    for (idx, clip) in candidates.enumerated() {
      guard !Task.isCancelled, current == revision else { return cache }
      guard validIDs.contains(clip.id) else { continue }
      let recognized = await read(clip)
      guard !Task.isCancelled, current == revision else { return cache }
      guard validIDs.contains(clip.id) else {
        cache.removeValue(forKey: clip.id)
        attempted.remove(clip.id)
        continue
      }
      attempted.insert(clip.id)
      if let recognized, !recognized.isEmpty {
        cache[clip.id] = recognized
        dirty = true
      }
      if dirty && idx + 1 < candidates.count && (idx == 0 || idx % 4 == 3) {
        dirty = false
        await onBatch(cache)
      }
    }
    // A superseded batch may have cached a hit just before cancellation.
    // Deliver it to the new subscriber even if all remaining images are blank.
    if !Task.isCancelled && current == revision {
      await onBatch(cache)
    }
    return cache
  }
}
