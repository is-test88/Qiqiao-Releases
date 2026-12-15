import AppKit
import Testing

@testable import Qiqiao

private func mergeItem(_ text: String, board: ClipBoard? = nil) -> Clip {
  var item = Clip(
    parts: [[NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)]],
    title: text, source: "synthetic", size: text.utf8.count)
  item.pinned = board != nil
  item.boardID = board?.id
  return item
}

@Test func mergeKeepsLocalOrderAndReusesRenamedBoardsOnRetry() throws {
  let local = ClipBoard(name: "Work", tint: .mint)
  let imported = ClipBoard(name: "work", tint: .blue)
  let other = ClipBoard(name: "work (2)", tint: .pink)
  let first = mergeItem("本机")
  let second = mergeItem("蓝", board: imported)
  let third = mergeItem("粉", board: other)
  let archive = ClipArchive(entries: [second, third], boards: [imported, other])
  let merged = try ClipMerge(archive, into: History(entries: [first], boards: [local]))
  #expect(merged.result.entries.map(\.id) == [first.id, second.id, third.id])
  #expect(merged.result.boards.map(\.name) == ["Work", "work (3)", "work (2)"])
  #expect(merged.result.boards.map(\.id) == [local.id, imported.id, other.id])
  #expect(merged.added == 2 && merged.newBoards == 2 && merged.conflicts == 0)
  var changed = merged.result
  changed.boards[1].name = "用户新名称"
  changed.boards[1].tint = .yellow
  let retry = try ClipMerge(archive, into: changed)
  #expect(retry.added == 0 && retry.newBoards == 0 && retry.duplicates == 2)
  #expect(retry.result.boards == changed.boards)
  #expect(retry.result.entries.map(\.id) == changed.entries.map(\.id))
}

@Test func mergeCountsChangedIdentityAndDifferentOwnershipWithoutOverwrite() throws {
  let board = ClipBoard(name: "测试", tint: .orange)
  let first = mergeItem("甲")
  let second = mergeItem("乙")
  let pinned = mergeItem("收藏", board: board)
  let local = History(entries: [first, second, pinned], boards: [board])
  // Keep the first ID, but make its payload match another local record.
  let data = try JSONEncoder().encode(first)
  var fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  fields["parts"] = [
    [NSPasteboard.PasteboardType.string.rawValue: Data("乙".utf8).base64EncodedString()]
  ]
  fields["title"] = "乙"
  let changed = try JSONDecoder().decode(
    Clip.self, from: JSONSerialization.data(withJSONObject: fields))
  var unfiled = pinned
  unfiled.boardID = nil
  let archive = ClipArchive(
    entries: [changed, unfiled, mergeItem("甲"), mergeItem("收藏")], boards: [])
  let merged = try ClipMerge(archive, into: local)
  #expect(merged.conflicts == 3 && merged.duplicates == 1 && merged.added == 0)
  #expect(merged.result.entries.map(\.parts) == local.entries.map(\.parts))
  #expect(merged.result.entries.map(\.boardID) == local.entries.map(\.boardID))
}

@Test func mergeReportsNameDifferencesWithoutChangingLocalHistory() throws {
  var local = mergeItem("会议地址")
  local.nickname = "本机名称"
  var incoming = mergeItem("会议地址")
  let current = History(entries: [local])
  for name in [nil, "其他名称", "本机名称"] {
    incoming.nickname = name
    let plan = try ClipMerge(ClipArchive(entries: [incoming], boards: []), into: current)
    #expect(plan.conflicts == (name == "本机名称" ? 0 : 1))
    #expect(plan.duplicates == (name == "本机名称" ? 1 : 0))
    #expect(plan.result.entries.map(\.id) == [local.id])
    #expect(plan.result.entries.first?.nickname == "本机名称")
  }
}

@Test func mergeFiltersBeforeCountingAndKeepsEmptyBoards() throws {
  let long = String(repeating: "👍🏽", count: 32)
  let local = ClipBoard(name: long, tint: .yellow)
  let empty = ClipBoard(name: long, tint: .pink)
  let chosen = ClipBoard(name: "保留", tint: .purple)
  let item = mergeItem("已收藏", board: chosen)
  let expired = mergeItem("过期")
  let archive = ClipArchive(entries: [expired, item], boards: [empty, chosen])
  let current = History(boards: [local])
  let now = expired.ordinaryDeadline
  let single = try ClipMerge(archive, into: current, boardID: chosen.id, now: now)
  #expect(single.result.boards == [local, chosen] && single.expired == 0 && single.added == 1)
  let all = try ClipMerge(archive, into: current, now: now)
  #expect(all.expired == 1 && all.newBoards == 2 && all.result.entries.map(\.id) == [item.id])
  #expect(ClipBoard.valid(all.result.boards, entries: all.result.entries))
  let justEmpty = try ClipMerge(archive, into: current, boardID: empty.id)
  #expect(justEmpty.newBoards == 1 && justEmpty.added == 0 && justEmpty.expired == 0)
  #expect(throws: ClipMerge.Failure.missingBoard) {
    try ClipMerge(archive, into: current, boardID: UUID())
  }
}

@Test func mergeCountsOnlyNewFileRecordsOnceWithoutReadingFiles() throws {
  let tag = NSPasteboard.PasteboardType.fileURL.rawValue
  let a = Data("file:///synthetic/a.txt".utf8)
  let b = Data("file:///synthetic/b.txt".utf8)
  let files = Clip(
    parts: [[tag: a], [tag: b]], title: "文件", source: "synthetic", size: a.count + b.count)
  let archive = ClipArchive(entries: [files, mergeItem("重复"), mergeItem("重复")], boards: [])
  let first = try ClipMerge(archive, into: History())
  #expect(first.added == 2 && first.files == 1 && first.duplicates == 1)
  let again = try ClipMerge(archive, into: first.result)
  #expect(again.files == 0 && again.added == 0 && again.duplicates == 3)
}

@Test func mergeCapacityNeverEvictsExistingRecords() throws {
  let current = History(entries: (0..<History.capacity).map { mergeItem(String($0)) })
  let archive = ClipArchive(entries: [mergeItem("新记录")], boards: [])
  #expect(throws: ClipMerge.Failure.capacity) { try ClipMerge(archive, into: current) }
  #expect(current.entries.count == History.capacity)
  let duplicate = ClipArchive(entries: [current.entries[0]], boards: [])
  let same = try ClipMerge(duplicate, into: current)
  #expect(same.duplicates == 1 && same.result.entries.map(\.id) == current.entries.map(\.id))
}

@Test func mergeRejectsByteOverflowEvenWhenCountFits() throws {
  let bytes = Data(repeating: 97, count: History.byteLimit / 4)
  let local = (0..<4).map { index in
    Clip(
      parts: [[NSPasteboard.PasteboardType.string.rawValue: bytes]],
      title: "样本 \(index)", source: "synthetic", size: bytes.count)
  }
  let archive = ClipArchive(entries: [mergeItem("a")], boards: [])
  #expect(throws: ClipMerge.Failure.capacity) {
    try ClipMerge(archive, into: History(entries: local))
  }
}
