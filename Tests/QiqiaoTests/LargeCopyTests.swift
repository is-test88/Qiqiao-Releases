import AppKit
import Testing

@testable import Qiqiao

@MainActor @Test func largeClipboardPayloadKeepsOnlyItsSliceAndSurvivesProducerRelease() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let payloads = [
    Data((0..<1025).flatMap { _ in (0...255).map(UInt8.init) }),
    Data(String(repeating: "七巧 A😀", count: 32_768).utf8),
  ]
  let types: [NSPasteboard.PasteboardType] = [.png, .string]
  try autoreleasepool {
    let items = try zip(payloads, types).map { payload, type in
      var storage = Data([1, 2, 3]) + payload + Data([4, 5, 6])
      let item = try #require(Clip.writer(for: [type.rawValue: storage[3..<(storage.count - 3)]]))
      storage.resetBytes(in: 0..<storage.count)
      return item
    }
    try #require(board.writeObjects(items))
  }
  let items = try #require(board.pasteboardItems)
  try #require(items.count == payloads.count)
  for i in payloads.indices {
    #expect(items[i].data(forType: types[i]) == payloads[i])
  }
}

@MainActor @Test func largeFileCopiesOnlyKeepReferences() async throws {
  let manager = FileManager.default
  let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try manager.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? manager.removeItem(at: root) }
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let files = ["合同.pdf", "年报.xlsx"].map { root.appendingPathComponent($0) }
  for file in files {
    try Data().write(to: file)
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    try handle.truncate(atOffset: 1 << 30)
  }
  try #require(board.writeObjects(files.map { $0 as NSURL }))
  let parts = try #require(await Clip.observe(name: board.name.rawValue, version: board.changeCount))
  let clip = try #require(Clip.assemble(parts, source: "合成文件"))
  #expect(clip.size < 4096)
  #expect(ClipFiles(clip).entries.count == 2)
  print("QQFILE sparse=2x1GiB payload=\(clip.size)")
}

@MainActor @Test func largeArticlePreservesTailAndSkipsOversizeBatch() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let text = String(repeating: "汉", count: 19_996) + "末尾检索"
  let version = try #require(Clip.writePlain(text, to: board))
  let start = ContinuousClock.now
  let parts = try #require(await Clip.observe(name: board.name.rawValue, version: version))
  let clip = try #require(Clip.assemble(parts, source: "合成文章"))
  let duration = start.duration(to: .now)
  #expect(clip.title.count == 180 && clip.size == 60_000)
  #expect(clip.plainText == text)
  #expect(await ClipSearch().find("末尾检索", entries: [clip], generation: 1) == [clip.id])
  print("QQARTICLE chars=20000 payload=\(clip.size) readAndAssemble=\(duration)")
  let rich = NSPasteboardItem()
  try #require(rich.setString(text, forType: .string))
  try #require(rich.setData(Data(repeating: 65, count: 16 * 1024 * 1024), forType: .html))
  board.clearContents()
  try #require(board.writeObjects([rich]))
  #expect(await Clip.observe(name: board.name.rawValue, version: version) == nil)
  let current = board.changeCount
  let rejected = await Clip.observe(name: board.name.rawValue, version: current) == nil
  #expect(rejected)
  #expect(board.changeCount == current && board.string(forType: .string) == text)
}

@Test func largeCopyCompactsOnlyOldOrdinaryRows() {
  // Model the byte totals without allocating a full history in the test runner.
  var history = History(entries: (0..<10_000).map { index in
    var clip = Clip(parts: [[:]], title: String(index), source: "", size: 6_710)
    clip.pinned = index.isMultiple(of: 2)
    return clip
  })
  let item = Clip(parts: [[:]], title: "新增", source: "", size: 16 * 1024 * 1024)
  let start = ContinuousClock.now
  let accepted = history.add(item)
  let elapsed = start.duration(to: .now)
  let kept = (History.byteLimit - item.size) / 6_710 - 5_000
  let expected = (0..<10_000).filter { $0.isMultiple(of: 2) || $0 < 2 * kept }
  #expect(accepted && history.entries.first?.id == item.id)
  #expect(history.entries.dropFirst().map(\.title).elementsEqual(expected.map(String.init)))
  print("QQCOMPACT removed=\(5000 - kept) duration=\(elapsed)")
}
