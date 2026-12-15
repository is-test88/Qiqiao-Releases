import Foundation

struct ClipBoard: Codable, Identifiable, Equatable, Sendable {
  enum Tint: String, Codable, CaseIterable {
    case orange = "橘"
    case pink = "粉"
    case blue = "蓝"
    case mint = "绿"
    case purple = "紫"
    case yellow = "黄"
  }
  let id: UUID
  var name: String
  var tint: Tint

  init(id: UUID = UUID(), name: String, tint: Tint) {
    self.id = id
    self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    self.tint = tint
  }
  static func valid(_ boards: [ClipBoard], entries: [Clip]) -> Bool {
    let ids = Set(boards.map(\.id))
    guard ids.count == boards.count, Set(boards.map { $0.name.lowercased() }).count == boards.count,
      boards.allSatisfy({
        !$0.name.isEmpty && $0.name.count <= 32 && $0.name.utf8.count <= 256
          && $0.name == $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
          && $0.name.rangeOfCharacter(from: .controlCharacters) == nil
      })
    else { return false }
    return entries.allSatisfy { clip in
      guard let id = clip.boardID else { return true }
      return clip.pinned && ids.contains(id)
    }
  }
}

extension History {
  @discardableResult mutating func saveBoard(_ board: ClipBoard) -> Bool {
    var next = boards
    if let index = next.firstIndex(where: { $0.id == board.id }) {
      next[index] = board
    } else {
      next.append(board)
    }
    guard ClipBoard.valid(next, entries: []) else { return false }
    boards = next
    return true
  }
  mutating func removeBoard(_ id: UUID) {
    boards.removeAll { $0.id == id }
    for i in entries.indices where entries[i].boardID == id {
      entries[i].boardID = nil
    }
  }
  mutating func moveBoard(_ id: UUID, to position: Int) {
    guard let i = boards.firstIndex(where: { $0.id == id }), boards.indices.contains(position)
    else { return }
    let moved = boards.remove(at: i)
    boards.insert(moved, at: position)
  }
  @discardableResult mutating func file(_ item: Clip, in board: UUID?) -> Bool {
    guard board == nil || boards.contains(where: { $0.id == board }),
      let i = entries.firstIndex(where: { $0.id == item.id && $0.created == item.created })
    else { return false }
    entries[i].fileKeepingStar(in: board)
    return true
  }
}
