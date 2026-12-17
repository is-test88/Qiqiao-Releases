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

  func snapshot() -> [UUID: String] {
    cache
  }

  func text(for id: UUID) -> String? {
    cache[id]
  }

  func reset() {
    cache.removeAll()
    attempted.removeAll()
    validIDs.removeAll()
  }

  @discardableResult
  func prune(keeping liveIDs: Set<UUID>) -> [UUID: String] {
    validIDs = liveIDs
    cache = cache.filter { liveIDs.contains($0.key) }
    attempted.formIntersection(liveIDs)
    return cache
  }

  /// Recognizes text for an image clip. Supports tall screenshots by slicing into overlapping tiles.
  static func recognizeClip(_ clip: Clip) -> String? {
    guard let data = imageData(for: clip),
      let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return nil }
    return recognizeImage(image)
  }

  static func imageData(for clip: Clip) -> Data? {
    guard clip.parts.count == 1, let part = clip.parts.first else { return nil }
    return part[NSPasteboard.PasteboardType.png.rawValue]
      ?? part[NSPasteboard.PasteboardType.tiff.rawValue]
  }

  static func tileRows(y: Int, height: Int, total: Int, overlap: Int) -> Range<Double> {
    let inset = Double(overlap / 2) / Double(height)
    return (y == 0 ? 0 : inset)..<(y + height == total ? 1 : 1 - inset)
  }

  static func recognizeImage(_ image: CGImage) -> String? {
    let width = image.width
    let height = image.height
    guard width >= 16, height >= 16, width <= 32767, height <= 65535 else { return nil }

    // Slice tall images so Vision does not downsample text into illegibility.
    if height > 2400 && Double(height) / Double(max(1, width)) > 2.2 {
      let tileHeight = 1800
      let overlap = 140
      var lines: [String] = []
      var y = 0
      while y < height {
        if Task.isCancelled { return nil }
        let h = min(tileHeight, height - y)
        let rect = CGRect(x: 0, y: y, width: width, height: h)
        let rows = tileRows(y: y, height: h, total: height, overlap: overlap)
        if let tile = image.cropping(to: rect),
          let chunk = try? autoreleasepool(invoking: { try ImageReading.words(tile, rows: rows) })
        {
          for rawLine in chunk.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty {
              lines.append(line)
            }
          }
        }
        if y + h >= height { break }
        y += tileHeight - overlap
      }
      let joined = lines.joined(separator: "\n")
      return joined.isEmpty ? nil : joined
    }

    guard let raw = try? autoreleasepool(invoking: { try ImageReading.words(image) }) else {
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
    let live = Set(entries.map(\.id))
    validIDs = live
    if forceRebuild {
      cache.removeAll()
      attempted.removeAll()
    } else {
      cache = cache.filter { live.contains($0.key) }
      attempted.formIntersection(live)
    }

    let candidates = entries.filter { clip in
      !attempted.contains(clip.id) && Self.imageData(for: clip) != nil
    }
    guard !candidates.isEmpty else {
      await onBatch(cache)
      return cache
    }

    var dirty = false
    for (idx, clip) in candidates.enumerated() {
      if Task.isCancelled || !validIDs.contains(clip.id) { break }
      let recognized = await Task.detached(priority: .background) {
        Self.recognizeClip(clip)
      }.value
      if Task.isCancelled { break }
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
      if dirty && (idx % 4 == 3 || idx == candidates.count - 1) {
        dirty = false
        await onBatch(cache)
      }
    }
    if dirty {
      await onBatch(cache)
    }
    return cache
  }
}
