import AppKit
import ImageIO

struct ClipAttachment: Codable, Sendable, Equatable {
  let reference: Data
  let bytes: Data
}

struct ClipArchive: Codable, Sendable {
  let entries: [Clip]
  let boards: [ClipBoard]
  var attachments: [ClipAttachment]? = nil

  private typealias Tag = NSPasteboard.PasteboardType
  private static let tags = Set(Clip.supported.map(\.rawValue) + [Clip.nativeColorTag, SheetBlocks.tag])

  private enum Failure: LocalizedError {
    case missing, board, capacity, metadata, duplicate, payload, reference, attachment, attachmentLimit, cancelled

    var errorDescription: String? {
      switch self {
      case .missing: "收藏板已不存在，请重新选择"
      case .board: "收藏板名称、标识或记录归属无效"
      case .capacity: "剪贴板记录超过容量限制，请按收藏板分批迁移"
      case .metadata: "记录时间、来源或标题无效，请检查备份"
      case .duplicate: "备份中存在重复的记录标识，请检查原始记录"
      case .payload: "记录包含受保护、不支持或损坏的内容，无法完整迁移"
      case .reference: "文件引用无效，无法完整迁移。请检查原记录"
      case .attachment: "附件清单为空、引用重复或与记录不匹配，请检查备份"
      case .attachmentLimit: "一次最多迁移 256 个附件，内容合计不超过 16 MiB"
      case .cancelled: "已取消剪贴板迁移"
      }
    }
  }

  static func snapshot(_ history: History, boardID: UUID?, now: Date = Date()) throws -> Self {
    let selected: [ClipBoard]
    if let boardID {
      selected = history.boards.filter { $0.id == boardID }
      guard !selected.isEmpty else { throw Failure.missing }
    } else {
      selected = history.boards
    }
    let clips = history.entries.filter {
      (boardID == nil || $0.boardID == boardID) && !$0.expired(at: now)
    }
    let result = Self(entries: clips, boards: selected)
    try result.validate()
    return result
  }

  // Count each reference, including repeated items. A matching public.url is an alternate
  // representation of the same item. Optional attachments never transfer access grants.
  var fileCount: Int {
    entries.reduce(0) { total, clip in
      total + (clip.compactText == nil ? clip.parts.count { $0[Tag.fileURL.rawValue] != nil } : 0)
    }
  }

  // Compare original bytes, not normalized URLs. Keep the lookup bounded by the
  // number of attachments, even when the selected clips contain many other files.
  func assets(for entries: [Clip]) -> [ClipAttachment] {
    guard let attachments, !attachments.isEmpty else { return [] }
    var pending = Set(attachments.map(\.reference))
    for clip in entries where clip.compactText == nil {
      for part in clip.parts {
        if let reference = part[Tag.fileURL.rawValue] {
          pending.remove(reference)
          if pending.isEmpty { return attachments }
        }
      }
    }
    return attachments.filter { !pending.contains($0.reference) }
  }

  // Expiration is evaluated at export and merge time, not when verifying an older backup.
  func validate() throws {
    guard entries.count <= History.capacity, boards.count <= History.capacity else {
      throw Failure.capacity
    }
    var pending = Set<Data>()
    if let attachments {
      guard !attachments.isEmpty else { throw Failure.attachment }
      guard attachments.count <= 256 else { throw Failure.attachmentLimit }
      var available = 16 * 1024 * 1024
      for asset in attachments {
        guard asset.bytes.count <= available else { throw Failure.attachmentLimit }
        available -= asset.bytes.count
        guard (1...16 * 1024).contains(asset.reference.count),
          pending.insert(asset.reference).inserted else { throw Failure.attachment }
      }
    }
    var metadata = 8 * 1024 * 1024
    for board in boards {
      guard board.name.utf8.count <= 256 else { throw Failure.board }
      metadata -= board.name.utf8.count
    }
    guard ClipBoard.valid(boards, entries: entries) else { throw Failure.board }

    var seen = Set<UUID>()
    var remaining = History.byteLimit
    for clip in entries {
      guard !Task.isCancelled else { throw Failure.cancelled }
      guard seen.insert(clip.id).inserted else { throw Failure.duplicate }
      // Titles are previews of arbitrary clipboard text, including tabs and newlines.
      // Multi-item clips add a count prefix; some applications have no localized name.
      guard clip.created.timeIntervalSinceReferenceDate.isFinite,
        clip.created > .distantPast, clip.created < .distantFuture,
        clip.validNickname, clip.title.utf8.count <= 16 * 1024, clip.title.count <= 256, !clip.title.utf8.contains(0),
        clip.source.utf8.count <= 1024, clip.source.rangeOfCharacter(from: .controlCharacters) == nil
      else { throw Failure.metadata }
      metadata -= clip.title.utf8.count + clip.source.utf8.count + (clip.nickname?.utf8.count ?? 0)
      guard metadata >= 0, (1...64).contains(clip.partCount),
        (0...min(remaining, 16 * 1024 * 1024)).contains(clip.size)
      else { throw Failure.capacity }
      guard let parts = clip.contentKey.resolved else { throw Failure.payload }
      var budget = clip.size
      for part in parts {
        guard part[SheetBlocks.tag] == nil || parts.count == 1,
          !part.isEmpty, part.count <= Self.tags.count,
          part.keys.allSatisfy(Self.tags.contains), Clip.safe(Array(part.keys))
        else { throw Failure.payload }
        for bytes in part.values {
          guard bytes.count <= budget else { throw Failure.capacity }
          budget -= bytes.count
        }
      }
      guard budget == 0 else { throw Failure.payload }
      remaining -= clip.size
      // ClipFiles.init parses URLs only. Never call selection(), create bookmarks,
      // resolve symlinks or check access to the original files during migration.
      guard ClipFiles(clip).entries.allSatisfy({ $0.url != nil }) else { throw Failure.reference }
      for part in parts {
        try Self.validate(part)
        if !pending.isEmpty, let reference = part[Tag.fileURL.rawValue] {
          pending.remove(reference)
        }
      }
    }
    guard pending.isEmpty else { throw Failure.attachment }
  }

  private static func validate(_ part: Clip.Part) throws {
    guard Clip.validColorPart(part) else { throw Failure.payload }
    for (tag, bytes) in part {
      switch tag {
      case SheetBlocks.tag:
        guard part.count == 1, let sheet = SheetBlocks(bytes),
          sheet.ranges.indices.allSatisfy({ i in
            guard let chunk = sheet.block(i) else { return false }
            return String(validating: chunk, as: UTF8.self) != nil
          }) else { throw Failure.payload }
      case Tag.string.rawValue:
        guard !bytes.isEmpty || part.count > 1, String(data: bytes, encoding: .utf8) != nil
        else { throw Failure.payload }
      case Tag.fileURL.rawValue, Clip.nativeColorTag:
        continue
      case Tag.URL.rawValue:
        // ClipDraft stores user-entered Unicode links as UTF-8, not necessarily percent-escaped.
        guard let text = String(data: bytes, encoding: .utf8),
          text.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
          let url = URL(string: text), let scheme = url.scheme?.lowercased()
        else { throw Failure.payload }
        if url.isFileURL || part[Tag.fileURL.rawValue] != nil {
          guard url.isFileURL, part[Tag.fileURL.rawValue] == bytes else { throw Failure.reference }
        } else if scheme == "https" || scheme == "http" {
          guard let host = url.host, !host.isEmpty else { throw Failure.payload }
        }
      case Tag.rtf.rawValue:
        guard bytes.starts(with: #"{\rtf"#.utf8) else { throw Failure.payload }
      case Tag.html.rawValue:
        guard !bytes.isEmpty else { throw Failure.payload }
      case Tag.png.rawValue, Tag.tiff.rawValue:
        guard let image = CGImageSourceCreateWithData(bytes as CFData, nil),
          CGImageSourceGetType(image) as String? == tag, CGImageSourceGetCount(image) > 0,
          CGImageSourceGetStatus(image) == .statusComplete else { throw Failure.payload }
      default: throw Failure.payload
      }
    }
  }
}
