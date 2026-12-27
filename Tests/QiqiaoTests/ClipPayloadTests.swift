import AppKit
import Testing

@testable import Qiqiao

private let textTag = NSPasteboard.PasteboardType.string.rawValue

private func bodyClip(_ data: Data) -> Clip {
  Clip(parts: [[textTag: data]], title: "样本", source: "测试", size: data.count, pinned: true)
}

// This is the unwrapped public representation used by previous releases.
private struct UnpackedClip: Codable, Equatable {
  let id: UUID
  let created: Date
  let parts: [[String: Data]]
  let title: String
  let source: String
  let size: Int
  let nickname: String?
  let pinned: Bool
  let boardID: UUID?
  let explicitStar: Bool?
}

@Test func largePlainTextKeepsTheOldArchiveShapeInBothDirections() throws {
  let data = Data(String(repeating: "七巧 — e\u{301} 👩🏽‍💻\r\n", count: 50_000).utf8)
  let old = UnpackedClip(
    id: UUID(), created: Date(timeIntervalSinceReferenceDate: 100), parts: [[textTag: data]],
    title: "原始标题", source: "测试", size: data.count, nickname: "自定义", pinned: true,
    boardID: UUID(), explicitStar: true)
  for binary in [false, true] {
    let bytes = binary ? try PropertyListEncoder().encode(old) : try JSONEncoder().encode(old)
    let item = binary ? try PropertyListDecoder().decode(Clip.self, from: bytes)
      : try JSONDecoder().decode(Clip.self, from: bytes)
    #expect(item.compactText != nil && item.sheetBlocks == nil && item.partCount == 1)
    #expect(item.hasTextRepresentation && item.plainText?.utf8.elementsEqual(data) == true)
    #expect(ClipKind.allCases.filter { $0.includes(item) } == [.all, .text])
    #expect(!ClipReadScope.eligible(item))
    let saved = binary ? try PropertyListEncoder().encode(item) : try JSONEncoder().encode(item)
    let restored = binary ? try PropertyListDecoder().decode(UnpackedClip.self, from: saved)
      : try JSONDecoder().decode(UnpackedClip.self, from: saved)
    #expect(restored == old)
  }
}

@Test func largePlainTextFallbacksKeepEveryOriginalByte() {
  let data = Data(repeating: 65, count: 1 << 20)
  var random = data
  var seed: UInt64 = 3
  for i in random.indices {
    seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    random[i] = 48 + UInt8(seed >> 58)
  }
  let cases: [[Clip.Part]] = [
    [[textTag: data, "public.html": Data("<b>A</b>".utf8)]], [[textTag: data], [textTag: data]],
    [["public.png": data]], [[textTag: data + Data([0xff])]], [[textTag: random]],
    [[textTag: Data("小文本".utf8)]], [[textTag: Data(repeating: 65, count: (16 << 20) + 1)]],
    [[textTag: Data(String(repeating: "a\tb\nc\td\n", count: 150_000).utf8)]],
    [[textTag: Data(String(repeating: "e\u{301}", count: 400_000).utf8)]],
  ]
  for parts in cases {
    let size = parts.flatMap(\.values).reduce(0) { $0 + $1.count }
    let item = Clip(parts: parts, title: "保留原文", source: "测试", size: size)
    #expect(item.compactText == nil && item.parts == parts)
  }
}

@MainActor @Test func compressedTextDragKeepsTheSingleOriginalFlavor() throws {
  let bytes = Data(String(repeating: "路径与正文 file:///synthetic/七巧\n", count: 35_000).utf8)
  let item = bodyClip(bytes)
  #expect(item.compactText != nil && ClipShelf(item) == nil)
  try ClipDrag.validate(item, checkAccess: false)
  // Exercise the item writer without communicating with any pasteboard.
  let writers = ClipDrag.writers(for: item)
  let writer = try #require(writers.first)
  #expect(writers.count == 1 && writer.types == [.string] && writer.data(forType: .string) == bytes)
  let empty = Clip(parts: [], title: "空", source: "测试", size: 0, pinned: true)
  #expect(throws: ClipDrag.Failure.unsupported) { try ClipDrag.validate(empty) }
}

@Test func compressedTextSearchHandlesSplitScalarsCancellationAndNewGenerations() async throws {
  let step = 128 << 10
  var bytes = Data(repeating: 65, count: step + 16)
  bytes.append(contentsOf: "e\u{301}字号👩🏽‍💻".utf8)
  bytes.append(contentsOf: String(repeating: "图", count: 400_000).utf8)
  bytes.append(contentsOf: "第十二页".utf8)
  let input = bytes.dropFirst(17)
  let item = bodyClip(input)
  let compact = try #require(item.compactText)
  #expect(compact.matches(input) && item.parts == [[textTag: input]])
  #expect(compact.ranges.indices.allSatisfy { i in
    guard let block = compact.block(i) else { return false }
    return String(validating: block, as: UTF8.self) != nil
  })
  let index = ClipSearch()
  let entries = [item]
  await index.prepare(entries, generation: 1, phonetic: false)
  let request = ClipRequest(generation: 1, text: "查无此记录")
  let task = Task.detached {
    withUnsafeCurrentTask { $0?.cancel() }
    return await index.page(request, entries: entries)
  }
  #expect(await task.value == nil)
  for query in ["ａａＥ字号👩🏽‍💻", "图第十二页", "字号👩🏽‍💻" + String(repeating: "图", count: 90_000)] {
    let key = ClipRequest(generation: 1, text: query)
    #expect(await index.page(key, entries: entries)?.offsets == [0])
  }
  await index.replaceHistory([], generation: 2, texts: [:])
  #expect(await index.page(request, entries: entries) == nil)
  #expect(await index.page(ClipRequest(generation: 2, text: "字号"), entries: [])?.offsets == [])
}

@Test func compressedTextDedupMergeAndEvictionUseOriginalSizeAndExactContent() throws {
  func item(_ marker: UInt8) -> Clip {
    var bytes = Data(repeating: 97, count: 16 << 20)
    bytes[bytes.count - 1] = marker
    return bodyClip(bytes)
  }
  var history = History(entries: [item(65), item(66), item(67), item(68)])
  let ids = history.entries.map(\.id)
  #expect(history.entries.allSatisfy { $0.compactText != nil })
  #expect(history.entries.reduce(0) { $0 + $1.size } == History.byteLimit)
  let imported = try ClipMerge(ClipArchive(entries: [item(67)], boards: []), into: history)
  #expect(imported.duplicates == 1 && imported.conflicts == 0 && imported.result.entries.map(\.id) == ids)
  #expect(throws: ClipMerge.Failure.capacity) {
    try ClipMerge(ClipArchive(entries: [item(69)], boards: []), into: history)
  }
  let blocked = history.add(item(69))
  #expect(!blocked && history.entries.map(\.id) == ids)
  history.entries[2].nickname = "保留昵称"
  history.entries[2].boardID = UUID()
  history.entries[2].explicitStar = true
  let board = history.entries[2].boardID
  let added = history.add(item(67))
  #expect(added && history.entries.map(\.id) == [ids[2], ids[0], ids[1], ids[3]])
  let head = history.entries[0]
  #expect(head.pinned && head.starred && head.nickname == "保留昵称" && head.boardID == board)
  history.entries[3].pinned = false
  let replacement = item(69)
  let evicted = history.add(replacement)
  #expect(evicted && history.entries.map(\.id) == [replacement.id, ids[2], ids[0], ids[1]])
}
