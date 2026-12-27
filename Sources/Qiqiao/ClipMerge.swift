import AppKit

struct ClipMerge: Sendable {
  let result: History
  let added: Int
  let newBoards: Int
  let duplicates: Int
  let conflicts: Int
  let expired: Int
  let files: Int

  enum Failure: LocalizedError {
    case missingBoard, invalidHistory, capacity

    var errorDescription: String? {
      switch self {
      case .missingBoard: "备份中没有所选收藏板，请重新选择"
      case .invalidHistory: "现有记录的标识或收藏板归属异常，未导入任何内容"
      case .capacity: "合并后会超过 1 万条或 64 MiB，请改选单个收藏板或先清理记录"
      }
    }
  }

  init(_ archive: ClipArchive, into current: History, boardID: UUID? = nil, now: Date = Date())
    throws
  {
    try archive.validate()
    let incoming = archive.boards.filter { boardID == nil || $0.id == boardID }
    guard boardID == nil || !incoming.isEmpty else { throw Failure.missingBoard }
    guard ClipBoard.valid(current.boards, entries: current.entries) else {
      throw Failure.invalidHistory
    }
    var next = current
    let existing = Set(current.boards.map(\.id))
    let occupied = Set(current.boards.map { $0.name.lowercased() })
    // A renamed board must not take another incoming board's original name.
    var reserved = occupied.union(incoming.map { $0.name.lowercased() })
    for var board in incoming where !existing.contains(board.id) {
      if occupied.contains(board.name.lowercased()) {
        board.name = Self.uniqueName(board.name, reserved: &reserved)
      }
      next.boards.append(board)
    }

    var ids = [UUID: Int]()
    var content = [ClipPayload: Int]()
    var remaining = History.byteLimit
    for (index, item) in current.entries.enumerated() {
      guard ids.updateValue(index, forKey: item.id) == nil,
        (0...remaining).contains(item.size)
      else { throw Failure.invalidHistory }
      remaining -= item.size
      content[item.contentKey] = index
    }
    var duplicates = 0
    var conflicts = 0
    var expired = 0
    var files = 0
    for item in archive.entries where boardID == nil || item.boardID == boardID {
      if item.expired(at: now) {
        expired += 1
        continue
      }
      // ID takes precedence even if the changed payload matches a different local record.
      if let index = ids[item.id] ?? content[item.contentKey] {
        let local = next.entries[index]
        if local.contentKey == item.contentKey && local.pinned == item.pinned && local.starred == item.starred
          && local.boardID == item.boardID && local.nickname == item.nickname
        {
          duplicates += 1
        } else {
          conflicts += 1
        }
        continue
      }
      // History.add can evict an existing item. Imports must fit in full or fail atomically.
      guard next.entries.count < History.capacity, item.size <= remaining else {
        throw Failure.capacity
      }
      remaining -= item.size
      ids[item.id] = next.entries.count
      content[item.contentKey] = next.entries.count
      next.entries.append(item)
      if item.compactText == nil, item.parts.contains(where: { $0[NSPasteboard.PasteboardType.fileURL.rawValue] != nil }) {
        files += 1
      }
    }
    try ClipArchive(entries: next.entries, boards: next.boards).validate()
    result = next
    added = next.entries.count - current.entries.count
    newBoards = next.boards.count - current.boards.count
    self.duplicates = duplicates
    self.conflicts = conflicts
    self.expired = expired
    self.files = files
  }

  private static func uniqueName(_ original: String, reserved: inout Set<String>) -> String {
    var base = original
    var number = 2
    while true {
      let suffix = " (\(number))"
      while base.count + suffix.count > 32 || base.utf8.count + suffix.utf8.count > 256 {
        base.removeLast()
      }
      let prefix = base.trimmingCharacters(in: .whitespacesAndNewlines)
      let name = (prefix.isEmpty ? "导入" : prefix) + suffix
      if reserved.insert(name.lowercased()).inserted { return name }
      number += 1
    }
  }
}
