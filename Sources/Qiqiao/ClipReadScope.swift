import AppKit

// A fixed set of texts reviewed individually by the user. Display names and board
// membership are neither evidence of origin nor permission to include other records.
struct ClipReadScope: Sendable {
  let entries: [Clip]

  enum Failure: LocalizedError {
    case count, changed, unsupported

    var errorDescription: String? {
      switch self {
      case .count: "请逐条选择 1 至 50 条文本"
      case .changed: "所选记录已变化，请重新核对全文"
      case .unsupported: "只能选择未过期、无文件路径或隐藏控制符的纯文本，每条最多 4096 字节"
      }
    }
  }

  init(history: History, ids: Set<UUID>, now: Date = Date()) throws {
    guard (1...50).contains(ids.count) else { throw Failure.count }
    var missing = ids
    var selected = [Clip]()
    for clip in history.entries where ids.contains(clip.id) {
      guard missing.remove(clip.id) != nil else { throw Failure.changed }
      guard Self.eligible(clip, now: now) else { throw Failure.unsupported }
      selected.append(clip)
    }
    guard missing.isEmpty else { throw Failure.changed }
    entries = selected
  }

  static func eligible(_ clip: Clip, now: Date = Date()) -> Bool {
    guard clip.compactText == nil, clip.created.timeIntervalSinceReferenceDate.isFinite, !clip.expired(at: now),
      clip.parts.count == 1, clip.parts[0].count == 1,
      let bytes = clip.parts[0][NSPasteboard.PasteboardType.string.rawValue],
      (1...4096).contains(bytes.count), clip.size == bytes.count,
      let text = String(data: bytes, encoding: .utf8), readable(text)
    else { return false }
    return !hasPath(text)
  }

  func search(_ query: String, limit: Int, now: Date = Date()) -> [String]? {
    guard (1...10).contains(limit), query.utf8.count <= 1024, (1...128).contains(query.count),
      Self.readable(query), !entries.contains(where: { $0.expired(at: now) })
    else { return nil }
    var matches = [String]()
    for clip in entries {
      guard let text = clip.plainText else { return nil }
      if text.range(of: query, options: .caseInsensitive) != nil {
        matches.append(text)
        if matches.count == limit { break }
      }
    }
    return matches
  }

  private static func readable(_ value: String) -> Bool {
    var visible = false
    for scalar in value.unicodeScalars {
      switch scalar.value {
      case 9, 10, 13: continue
      case 0...31, 127...159, 0xFFFC, 0xFFFD: return false
      default: break
      }
      let properties = scalar.properties
      guard properties.generalCategory != .format, !properties.isDefaultIgnorableCodePoint,
        !properties.isNoncharacterCodePoint
      else { return false }
      if !properties.isWhitespace { visible = true }
    }
    return visible
  }

  private static let paths = try? NSRegularExpression(
    pattern: #"(?i)(?:\bfile:|file:/|(?<![a-z0-9])[a-z]:[/\\]|\\\\"#
      + #"|(?:^|[\s"'=(:,;，：。‘“（【\[<])(?:~|\.{1,2})?/(?:\S|$)"#
      + #"|/(?:Users|Volumes|private|tmp|var|System|Applications|Library|home|etc)/"#
      + #"|(?:^|\s)[\w.-]+[/\\](?:[\w.-]+[/\\]|[\w.-]+\.\w+))"#)

  private static func hasPath(_ text: String) -> Bool {
    guard let paths else { return true }
    func matches(_ value: String) -> Bool {
      paths.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }
    if matches(text) { return true }
    guard text.contains("%"), let decoded = text.removingPercentEncoding else { return false }
    return matches(decoded)
  }
}
