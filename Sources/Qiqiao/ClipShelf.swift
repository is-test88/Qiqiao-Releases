import AppKit

/// A file record may offer the same path as text. Never turn a text-only part into a file.
struct ClipShelf: Sendable {
  private let item: Clip
  let files: ClipFiles

  init?(_ item: Clip) {
    typealias Tag = NSPasteboard.PasteboardType
    let allowed: Set<String> = [Tag.fileURL.rawValue, Tag.URL.rawValue, Tag.string.rawValue]
    guard item.compactText == nil, (1...64).contains(item.parts.count), !item.expired(at: Date()),
      item.parts.allSatisfy({ part in
        part[Tag.fileURL.rawValue] != nil && part.keys.allSatisfy(allowed.contains)
          && part.values.allSatisfy { $0.count <= 16 * 1024 }
      })
    else { return nil }

    let files = ClipFiles(item)
    guard files.entries.count == item.parts.count else { return nil }
    for entry in files.entries {
      guard let url = entry.url, ShelfIntake.local(url) else { return nil }
      let part = item.parts[entry.id]
      if let alias = part[Tag.URL.rawValue], alias != part[Tag.fileURL.rawValue] { return nil }
      if let string = part[Tag.string.rawValue] {
        guard let text = String(data: string, encoding: .utf8),
          text == url.absoluteString || text == url.path || text == url.lastPathComponent
        else { return nil }
      }
    }
    self.item = item
    self.files = files
  }

  enum Failure: String, Error {
    case changed = "文件记录已变化，请重新选择"
    case closed = "目标暂存架已关闭，请重新选择"
    case full = "最多打开 32 个暂存架，请先关闭一个"
  }

  // History can move while checking access. A new copy may even reuse the same UUID.
  func validate(_ target: ShelfTarget, entries: [Clip], deck: ShelfDeck, now: Date = Date())
    throws(Failure)
  {
    guard let live = entries.first(where: { $0.id == item.id }),
      live.created == item.created, live.source == item.source, live.parts == item.parts,
      !live.expired(at: now)
    else { throw .changed }
    switch target {
    case .page(let id):
      guard deck.pages.contains(where: { $0.id == id }) else { throw .closed }
    case .new:
      guard deck.pages.count < ShelfDeck.maxPages else { throw .full }
    }
  }
}
