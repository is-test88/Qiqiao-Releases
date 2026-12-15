import AppKit

// Keep only identities in panel state. Resolve against the live, visible rows at action time.
struct ClipBatch {
  enum Failure: Error, Equatable {
    case empty, stale, boardMissing, expiredFavorite, unavailable, nonText, tooManyParts, tooLarge

    var message: String {
      switch self {
      case .empty: "请先选择记录"
      case .stale: "所选记录或显示范围已变化，请重新选择"
      case .boardMissing: "收藏板已删除，请重新选择"
      case .expiredFavorite: "部分收藏已超过普通保留期，请逐条确认取消收藏"
      case .unavailable: "部分内容无法复制，请重新选择"
      case .nonText: "部分内容无法转为纯文本，请按原格式复制"
      case .tooManyParts: "原格式一次最多复制 64 个子项，请分批复制"
      case .tooLarge: "合并后超过 16 MiB，请分批复制"
      }
    }
  }

  enum Action {
    case pin(Bool)
    case star(Bool)
    case move(UUID?)
    case deleteUnpinned
  }

  private struct Stamp: Equatable {
    let created: Date
    let pinned: Bool
    let starred: Bool
    let board: UUID?
    init(_ item: Clip) {
      created = item.created
      pinned = item.pinned
      starred = item.starred
      board = item.boardID
    }
  }
  private var selected: [UUID: Stamp] = [:]
  var count: Int { selected.count }
  var removable: Int { selected.values.count(where: { !$0.pinned }) }
  func contains(_ item: Clip) -> Bool { selected[item.id] == Stamp(item) }
  mutating func toggle(_ item: Clip) {
    selected[item.id] = contains(item) ? nil : Stamp(item)
  }
  mutating func selectAll(_ visible: some Sequence<Clip>) {
    selected.removeAll(keepingCapacity: true)
    for item in visible { selected[item.id] = Stamp(item) }
  }

  // Require exactly one live match for every selection. Never silently shrink the operation.
  private func positions(in history: History, now: Date) throws(Failure) -> [UUID: Int] {
    guard !selected.isEmpty else { throw .empty }
    var positions: [UUID: Int] = [:]
    for (index, item) in history.entries.enumerated() where selected[item.id] != nil {
      guard contains(item), !item.expired(at: now), positions[item.id] == nil else { throw .stale }
      positions[item.id] = index
    }
    guard positions.count == count else { throw .stale }
    return positions
  }

  func resolve(in history: History, visible: some Sequence<Clip>, now: Date = Date())
    throws(Failure) -> Selection
  {
    var positions = try positions(in: history, now: now)
    var items = [Clip]()
    items.reserveCapacity(count)
    for row in visible where selected[row.id] != nil {
      guard contains(row), let i = positions.removeValue(forKey: row.id) else { throw .stale }
      items.append(history.entries[i])
    }
    guard positions.isEmpty else { throw .stale }
    return Selection(batch: self, items: items)
  }

  struct Selection {
    fileprivate let batch: ClipBatch
    fileprivate let items: [Clip]
    var count: Int { items.count }

    func enqueue(into queue: inout PasteQueue) {
      queue.enqueue(contentsOf: items.map(\.id))
    }

    func combined(plain: Bool) throws(Failure) -> Clip {
      typealias Tag = NSPasteboard.PasteboardType
      let limit = 16 * 1024 * 1024
      var parts = [Clip.Part]()
      var text = Data()
      var size = 0
      let textTags = Set([Tag.string, .URL, .html, .rtf].map(\.rawValue) + [Clip.nativeColorTag, SheetBlocks.tag])
      for item in items {
        guard !item.parts.isEmpty else { throw .unavailable }
        for part in item.parts {
          guard !part.isEmpty, Clip.safe(Array(part.keys)), Clip.validColorPart(part)
          else { throw .unavailable }
          if let packed = part[SheetBlocks.tag] {
            guard let sheet = SheetBlocks(packed) else { throw .unavailable }
            guard sheet.count <= limit - (plain ? text.count : size) else { throw .tooLarge }
            if !plain {
              guard parts.count < 64, let raw = sheet.unpack() else { throw .unavailable }
              size += raw.count
              parts.append([Tag.string.rawValue: raw])
              continue
            }
          }
          if plain {
            guard part.keys.allSatisfy(textTags.contains),
              let bytes = part[Tag.string.rawValue] ?? part[Tag.URL.rawValue] ?? part[SheetBlocks.tag].flatMap({ SheetBlocks($0)?.unpack() }),
              !bytes.isEmpty
            else { throw .nonText }
            if let url = part[Tag.URL.rawValue],
              String(decoding: url.prefix(5), as: UTF8.self).lowercased() == "file:"
            {
              throw .nonText
            }
            let separator = text.isEmpty ? 0 : 1
            guard bytes.count <= limit - text.count - separator else { throw .tooLarge }
            guard String(data: bytes, encoding: .utf8) != nil else { throw .nonText }
            if separator == 1 { text.append(10) }
            text.append(bytes)
          } else {
            guard parts.count < 64 else { throw .tooManyParts }
            for bytes in part.values {
              guard bytes.count <= limit - size else { throw .tooLarge }
              size += bytes.count
            }
            parts.append(part)
          }
        }
      }
      if plain {
        parts = [[Tag.string.rawValue: text]]
        size = text.count
      }
      return Clip(parts: parts, title: "合并复制 · \(count) 条", source: "七巧", size: size)
    }

    @discardableResult
    func apply(_ action: Action, to history: inout History, now: Date = Date()) throws(Failure)
      -> Int
    {
      let positions = try batch.positions(in: history, now: now)
      switch action {
      case .deleteUnpinned:
        let before = history.entries.count
        history.entries.removeAll { positions[$0.id] != nil && !$0.pinned }
        return before - history.entries.count
      case .move(let board):
        guard board == nil || history.boards.contains(where: { $0.id == board }) else {
          throw .boardMissing
        }
      case .pin(false):
        guard !items.contains(where: { $0.pinned && $0.ordinaryDeadline <= now }) else {
          throw .expiredFavorite
        }
      case .star(false):
        guard !items.contains(where: { $0.starred && $0.boardID == nil && $0.ordinaryDeadline <= now })
        else { throw .expiredFavorite }
      case .star(true), .pin(true): break
      }
      var changed = 0
      for i in positions.values {
        switch action {
        case .star(let value):
          guard history.entries[i].starred != value else { continue }
          history.entries[i].starred = value
        case .pin(let pinned):
          guard history.entries[i].pinned != pinned else { continue }
          history.entries[i].pinned = pinned
        case .move(let board):
          guard !history.entries[i].pinned || history.entries[i].boardID != board else { continue }
          history.entries[i].fileKeepingStar(in: board)
        case .deleteUnpinned: continue
        }
        changed += 1
      }
      return changed
    }
  }
}
