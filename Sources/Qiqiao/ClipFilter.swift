import AppKit

enum ClipKind: String, CaseIterable {
  case all = "全部类型"
  case text = "文本"
  case rich = "富文本"
  case url = "网址"
  case color = "颜色"
  case image = "图片"
  case file = "文件"
  case multiple = "多项"
  func includes(_ clip: Clip) -> Bool {
    if self == .all { return true }
    if clip.compactText != nil { return self == .text }
    if self == .multiple { return clip.parts.count > 1 }
    return clip.parts.contains { part in
      func has(_ type: NSPasteboard.PasteboardType) -> Bool { part[type.rawValue] != nil }
      switch self {
      case .text: return part[SheetBlocks.tag] != nil || has(.string) && part[Clip.nativeColorTag] == nil
      case .color: return ClipColor.detect(part) != nil
      case .rich: return has(.html) || has(.rtf)
      case .image: return has(.png) || has(.tiff)
      case .file: return has(.fileURL)
      case .url:
        if has(.fileURL) { return false }
        if has(.URL) { return true }
        guard let data = part[NSPasteboard.PasteboardType.string.rawValue], data.count <= 8192,
          let text = String(data: data, encoding: .utf8),
          let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let host = url.host, !host.isEmpty
        else { return false }
        return ["http", "https"].contains(url.scheme?.lowercased() ?? "")
      default: return false
      }
    }
  }
}
enum ClipAge: String, CaseIterable {
  case all = "全部时间"
  case today = "今天"
  case week = "近 7 天"
  case month = "近 30 天"
  case older = "30 天前"
  func bounds(now: Date, calendar: Calendar) -> Range<Date>? {
    guard self != .all else { return nil }
    let today = calendar.startOfDay(for: now)
    func shift(_ days: Int) -> Date {
      calendar.date(byAdding: .day, value: days, to: today) ?? today
    }
    switch self {
    case .today: return today..<shift(1)
    case .week: return shift(-6)..<shift(1)
    case .month: return shift(-29)..<shift(1)
    case .older: return Date.distantPast..<shift(-29)
    case .all: return nil
    }
  }
}
struct ClipFilter: Equatable {
  var kind = ClipKind.all
  var age = ClipAge.all
  var pinned = false
  var starred = false
  var source: String?
  var boardID: UUID?

  func emptyTitle(in boards: [ClipBoard]) -> String {
    if let boardID, let board = boards.first(where: { $0.id == boardID }) {
      return "「" + board.name + "」里没有匹配的记录"
    }
    if starred { return "星标中没有匹配的记录" }
    if pinned { return "固定记录中没有匹配项" }
    return "没有匹配的历史记录"
  }

  func accepts(_ clip: Clip, during bounds: Range<Date>?) -> Bool {
    (boardID == nil || boardID == clip.boardID) && (!pinned || clip.pinned) && (!starred || clip.starred)
      && (source == nil || source == clip.source)
      && (bounds?.contains(clip.created) ?? true) && kind.includes(clip)
  }
}

struct ClipRemoval {
  private var versions: [UUID: Date] = [:]
  let includePinned: Bool
  let expiredFavorite: Bool
  var count: Int { versions.count }
  init(_ items: [Clip] = [], includePinned: Bool = false, expiredFavorite: Bool = false) {
    self.expiredFavorite = expiredFavorite
    self.includePinned = includePinned
    for item in items where includePinned || !item.pinned { versions[item.id] = item.created }
  }
  // Keep only IDs and creation times in view state. Resolve a short, single-line
  // excerpt from the same live version the destructive action would remove.
  func detail(in entries: [Clip]) -> String? {
    guard count == 1 else { return nil }
    guard let item = entries.first(where: contains) else { return "这条记录已变化，无法删除原版本。" }
    let separators = CharacterSet.controlCharacters.union(.whitespacesAndNewlines)
    let title = String(item.title.unicodeScalars.prefix(180))
      .components(separatedBy: separators).filter { !$0.isEmpty }.joined(separator: " ")
    let excerpt = title.isEmpty ? "无标题" : String(title.prefix(36)) + (title.count > 36 ? "…" : "")
    return excerpt + "（" + item.created.formatted(date: .numeric, time: .standard) + "）"
  }

  func contains(_ item: Clip) -> Bool {
    (includePinned || !item.pinned) && versions[item.id] == item.created
  }
}

extension ClipFilter {
  mutating func stepBoard(_ boards: [ClipBoard], by step: Int) {
    guard !boards.isEmpty, step == 1 || step == -1 else { return }
    let index = boards.firstIndex { $0.id == boardID } ?? (step > 0 ? -1 : 0)
    starred = false
    boardID = boards[(index + step + boards.count) % boards.count].id
  }
}
