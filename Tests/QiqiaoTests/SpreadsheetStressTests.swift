import AppKit
import CryptoKit
import Testing
@testable import Qiqiao

// Run in a fresh release test process. No system clipboard or history files are touched.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["QQ_TABLE_STRESS"] == "1"))
func spreadsheetStress() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let binary = root.appendingPathComponent("writer")
  let compiler = Process()
  compiler.executableURL = URL(filePath: "/usr/bin/swiftc")
  let scripts = URL(filePath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts")
  compiler.arguments = ["-O", scripts.appendingPathComponent("SpreadsheetProvider.swift").path, "-o", binary.path]
  try compiler.run()
  compiler.waitUntilExit()
  try #require(compiler.terminationStatus == 0)
  func memory() -> String {
    var stats = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &stats) {
      $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
      }
    }
    precondition(result == 0)
    return "bytes=\(stats.ri_phys_footprint) peak=\(stats.ri_lifetime_max_phys_footprint)"
  }
  for (rows, cols, value, rich) in [(2150, 29, "42", true), (2150, 29, "数据", true),
    (20000, 200, "42", true), (20000, 200, "42", false),
    (20000, 100, "数据", true), (20000, 200, "mixed", true), (30000, 300, "12345", true), (50000, 300, "数据", false)] {
    let producer = Process()
    let pipe = Pipe()
    producer.executableURL = binary
    producer.arguments = [String(rows), String(cols), value, String(rich)]
    producer.standardOutput = pipe
    try producer.run()
    defer { if producer.isRunning { producer.terminate() } }
    let name = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self)
      .trimmingCharacters(in: .newlines)
    try #require(!name.isEmpty)
    let board = NSPasteboard(name: .init(name))
    defer { board.releaseGlobally() }
    let size = rows * (cols * (value.utf8.count + 1) + 1) + 2 - value.utf8.count
    let version = board.changeCount
    print("TABLE \(rows)x\(cols) rich=\(rich) text=\(size) before \(memory())")
    var worst = Duration.zero
    let pulse = Task { @MainActor in
      var previous = ContinuousClock.now
      while !Task.isCancelled {
        try await Task.sleep(for: .milliseconds(2))
        let now = ContinuousClock.now
        worst = max(worst, previous.duration(to: now))
        previous = now
      }
    }
    defer { pulse.cancel() }
    try await Task.sleep(for: .milliseconds(5))
    let start = ContinuousClock.now
    let parts = await Clip.observe(name: board.name.rawValue, version: version, sourceID: "com.microsoft.Excel")
    let read = start.duration(to: .now)
    if let parts, let clip = Clip.assemble(parts, source: "Microsoft Excel") {
      if size >= 2 << 20 {
        let sheet = try #require(clip.sheetBlocks)
        #expect(sheet.count == size)
        #expect(clip.size < size)
        #expect(sheet.block(sheet.ranges.count - 1)?.suffix(4) == Data("97\r\n".utf8))
      } else {
        let output = NSPasteboard.withUniqueName()
        defer { output.releaseGlobally() }
        #expect(clip.restore(to: output))
        #expect(output.data(forType: .string) == board.data(forType: .string))
        #expect(clip.size == size)
      }
      #expect(ClipKind.text.includes(clip))
      var history = History()
      let add = ContinuousClock.now
      #expect((history.add(clip)) == true)
      #expect((history.add(clip)) == true)
      #expect(history.entries.count == 1)
      let added = add.duration(to: .now)
      let search = ClipSearch()
      let cold = ContinuousClock.now
      let found = await search.page(ClipRequest(generation: 1, text: "\t97\r\n"), entries: history.entries)
      #expect(found?.offsets == [0])
      print("TABLE accepted \(clip.size) addTwice=\(added) search=\(cold.duration(to: .now)) \(memory())")
      let dir = root.appendingPathComponent(UUID().uuidString)
      let store = Vault(.history, directory: dir, testKey: SymmetricKey(size: .bits256))
      let save = ContinuousClock.now
      try await store.save(.init(clips: history.entries))
      print("TABLE save=\(save.duration(to: .now)) \(memory())")
      let restored = try await store.load()
      #expect(restored?.clips.first?.parts == clip.parts)
    } else { Issue.record("Table not recorded") }
    #expect(parts != nil)
    #expect(board.changeCount == version)
    try await Task.sleep(for: .milliseconds(10))
    print("TABLE read=\(read) maxMainInterval=\(worst) \(memory())")
    pulse.cancel()
    let next = try #require(Clip.writePlain("next", to: board))
    let recovered = await Clip.observe(name: name, version: next)
    #expect(recovered?.first?[NSPasteboard.PasteboardType.string.rawValue] == Data("next".utf8))
    producer.waitUntilExit()
    let requested = pipe.fileHandleForReading.readDataToEndOfFile()
    print("TABLE requestedHTML=\(!requested.isEmpty)")
    #expect(requested.isEmpty)
  }
}

@MainActor @Test func spreadsheetFormatsAndPrivacy() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let html = Data("<table></table>".utf8)
  let small = Data("A\tB\r\n1\t2".utf8)
  let large = Data(String(repeating: "甲\t乙\r\n", count: 240_000).utf8)
  func publish(_ data: Data, hidden: Bool = false) throws {
    board.clearContents()
    let item = NSPasteboardItem()
    try #require(item.setData(data, forType: .string))
    try #require(item.setData(html, forType: .html))
    if hidden { try #require(item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))) }
    try #require(board.writeObjects([item]))
  }
  func read(_ source: String) async -> [Clip.Part]? {
    await Clip.observe(name: board.name.rawValue, version: board.changeCount, sourceID: source)
  }
  try publish(small)
  let textKey = NSPasteboard.PasteboardType.string.rawValue
  let htmlKey = NSPasteboard.PasteboardType.html.rawValue
  let excel = "com.microsoft.Excel"
  #expect(await read(excel) == [[textKey: small, htmlKey: html]])
  let old = board.changeCount
  try publish(large)
  #expect(await Clip.observe(name: board.name.rawValue, version: old, sourceID: excel) == nil)
  let packed = try #require(await read(excel))
  let captured = try #require(Clip.assemble(packed, source: "Excel"))
  #expect(captured.sheetBlocks?.unpack() == large)
  let copy = NSPasteboard.withUniqueName()
  defer { copy.releaseGlobally() }
  #expect(captured.restore(to: copy))
  #expect(copy.data(forType: .string) == large)
  #expect(copy.types?.contains(.init(SheetBlocks.tag)) == false)
  #expect(await read("com.apple.iWork.Numbers") == packed)
  #expect(await read("com.apple.TextEdit") == [[textKey: large, htmlKey: html]])
  #expect(board.data(forType: .html) == html)
  try publish(large, hidden: true)
  #expect(await read(excel) == nil)
}

@Test func spreadsheetSearchKeepsUnicodeSemantics() async {
  let cells = String(repeating: "金额\t42\r\n", count: 32_000)
  for (suffix, query) in [("月底结算", "底结"), ("ＲÉSUMÉ", "resume"), ("ABC", "abc"),
    ("e\u{301}chéance", "echeance")] {
    let data = Data((cells + suffix).utf8)
    let clip = Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: data]],
      title: "表格", source: "Excel", size: data.count)
    let search = ClipSearch()
    #expect(await search.find(query, entries: [clip], generation: 1) == [clip.id])
    #expect(await search.find("不存在", entries: [clip], generation: 1).isEmpty)
  }
}

@MainActor @Test func spreadsheetBlockBoundaries() async throws {
  let row = "甲\tＲÉSUMÉ\t乙\r\n"
  let original = Data(String(repeating: row, count: 130_000).utf8)
  let packed = try #require(SheetBlocks.pack(original))
  let sheet = try #require(SheetBlocks(packed))
  #expect(sheet.unpack() == original)
  #expect(SheetBlocks(Data(packed.dropLast())) == nil)
  #expect(SheetBlocks(Data(repeating: 255, count: 16)) == nil)
  var corrupt = packed
  corrupt[0] ^= 1
  #expect(SheetBlocks(corrupt)?.unpack() == nil)
  let clip = try #require(Clip.assemble([[SheetBlocks.tag: packed]], source: "Excel"))
  try ClipArchive(entries: [clip], boards: []).validate()
  #expect(clip.plainText == String(decoding: original, as: UTF8.self))
  let search = ClipSearch()
  #expect(await search.find("resume", entries: [clip], generation: 1) == [clip.id])
  #expect(await search.find("notpresent", entries: [clip], generation: 1).isEmpty)
}

@MainActor @Test func spreadsheetMediumRangeSkipsExpensiveRenderingsAndRecordsAllCells() async throws {
  let board = NSPasteboard.withUniqueName()
  let restored = NSPasteboard.withUniqueName()
  let defaults = UserDefaults(suiteName: UUID().uuidString)!
  let model = Model(clipDefaults: defaults)
  defer { model.record(false); board.releaseGlobally(); restored.releaseGlobally() }
  model.startWatching(board, trackForeground: true) { ("com.microsoft.Excel", "Excel") }
  let row = (1...29).map(String.init).joined(separator: "\t")
  let text = (1...2150).map { "\($0)-" + row }.joined(separator: "\r\n") + "\r\n"
  let bytes = Data(text.utf8)
  #expect(bytes.count < 2 << 20)
  let item = NSPasteboardItem()
  try #require(item.setData(bytes, forType: .string))
  try #require(item.setData(Data(repeating: 42, count: 17 << 20), forType: .tiff))
  board.clearContents()
  try #require(board.writeObjects([item]))
  let stamp = board.changeCount
  for _ in 0..<100 where model.history.entries.isEmpty { try await Task.sleep(for: .milliseconds(15)) }
  #expect(board.changeCount == stamp)
  #expect(board.data(forType: .string) == bytes)
  let clip = try #require(model.history.entries.first)
  #expect(clip.parts[0].count == 1)
  #expect(clip.restore(to: restored))
  #expect(restored.data(forType: .string) == bytes)
  #expect(model.history.entries.count == 1)
}

@MainActor @Test func spreadsheetAlternateTextFlavorsKeepSparseCellsAfterAppSwitch() throws {
  let text = String(repeating: "甲\t\t乙\r\n", count: 500)
  let expected = Data(text.utf8)
  #expect(expected.count < 64 << 10)
  for (type, encoding) in [("public.utf16-plain-text", String.Encoding.utf16LittleEndian),
    ("public.utf16-external-plain-text", .utf16), ("public.tab-separated-values-text", .utf8)] {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let item = NSPasteboardItem()
    let input = try #require(text.data(using: encoding))
    try #require(item.setData(input, forType: .init(type)))
    try #require(item.setData(Data([1]), forType: .init("com.microsoft.biff8")))
    try #require(item.setData(Data("<table></table>".utf8), forType: .html))
    try #require(board.writeObjects([item]))
    let parts = try #require(Clip.payload(board, version: board.changeCount, sourceID: "com.apple.TextEdit"))
    #expect(parts == [[NSPasteboard.PasteboardType.string.rawValue: expected]])
  }
}
