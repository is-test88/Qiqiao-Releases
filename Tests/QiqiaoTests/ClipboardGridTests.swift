import AppKit
import Testing

@testable import Qiqiao

@MainActor @Test func standardGridSurvivesSwitchWithoutVendorTags() async throws {
  let source = NSPasteboard.withUniqueName()
  let copy = NSPasteboard.withUniqueName()
  defer { source.releaseGlobally(); copy.releaseGlobally() }
  let tsv = NSPasteboard.PasteboardType("public.tab-separated-values-text")
  let row = String(repeating: "北京AB123\t", count: 27) + "\t最后一列\r\n"
  let bytes = Data((String(repeating: row, count: 2149) + String(repeating: "\t", count: 28)
    + "唯一尾标END42\r\n").utf8)
  let item = NSPasteboardItem()
  try #require(item.setData(bytes, forType: tsv))
  try #require(item.setData(Data(repeating: 42, count: 17 << 20), forType: .tiff))
  try #require(source.writeObjects([item]))
  let version = source.changeCount
  let parts = try #require(await Clip.observe(
    name: source.name.rawValue, version: version, sourceID: "com.apple.TextEdit"))
  let clip = try #require(Clip.assemble(parts, source: "表格"))
  #expect(clip.parts.first?.count == 1)
  #expect(clip.restore(to: copy))
  #expect(copy.data(forType: .string) == bytes)
  #expect(source.changeCount == version)
  #expect(source.data(forType: tsv) == bytes)

  let hidden = NSPasteboardItem()
  try #require(hidden.setData(bytes, forType: tsv))
  try #require(hidden.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")))
  source.clearContents()
  try #require(source.writeObjects([hidden]))
  #expect(await Clip.observe(name: source.name.rawValue, version: source.changeCount) == nil)
}

@Test func gridSearchFoldsProductCodesWithoutLosingUnicodeOrCellBoundaries() async throws {
  let row = String(repeating: "混合SKU456\t", count: 28) + "最后一列\r\n"
  for rows in [2150, 8000] {
    let half = String(repeating: row, count: rows / 2)
    let bytes = Data((half + "中间ID007\t校验\r\n" + half + "唯一尾标END42\r\n").utf8)
    let part: Clip.Part
    if rows == 2150 {
      part = [NSPasteboard.PasteboardType.string.rawValue: bytes]
    } else {
      part = [SheetBlocks.tag: try #require(SheetBlocks.pack(bytes))]
    }
    let clip = try #require(await Clip.assemble([part], source: "表格"))
    let index = ClipSearch()
    for text in ["尾标end42", "中间ｉｄ００７", "id007\t校验", "校验\r\n混合Sku"] {
      let page = await index.page(ClipRequest(generation: 1, text: text), entries: [clip])
      #expect(page?.offsets == [0])
    }
    let miss = await index.page(ClipRequest(generation: 1, text: "sku456最后一列"), entries: [clip])
    #expect(miss?.offsets == [])
  }
}

@MainActor @Test func largeRichGridWithoutVendorTagsKeepsCells() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let row = String(repeating: "行列1234\t", count: 125) + "末列\r\n"
  let text = Data(String(repeating: row, count: 11277).utf8)
  let item = NSPasteboardItem()
  try #require(item.setData(text, forType: .string))
  try #require(item.setData(Data(count: 17 << 20), forType: .html))
  try #require(board.writeObjects([item]))
  for source in ["com.kingsoft.wpsoffice.mac", "com.microsoft.Excel", "com.apple.iWork.Numbers", "other.editor"] {
    let parts = await Clip.observe(name: board.name.rawValue, version: board.changeCount, sourceID: source)
    let clip = try #require(parts.flatMap { Clip.assemble($0, source: source) })
    let restored = clip.sheetBlocks?.unpack()
    #expect(restored == text)
  }
}

@MainActor @Test func unmarkedGridFallbackPreservesTextAndRichProse() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  for (row, rich) in [("甲\t乙\r", false), ("这段是正文，没有表格。\n", true)] {
    let bytes = Data(String(repeating: row, count: 11000).utf8)
    let item = NSPasteboardItem()
    let html = rich ? Data("<p>正文</p>".utf8) : Data(count: 17 << 20)
    try #require(item.setData(bytes, forType: .string))
    try #require(item.setData(html, forType: .html))
    board.clearContents()
    try #require(board.writeObjects([item]))
    let clip = try #require(Clip.read(board, source: "编辑器"))
    #expect(clip.plainText == String(decoding: bytes, as: UTF8.self))
    #expect((clip.parts.first?[NSPasteboard.PasteboardType.html.rawValue] != nil) == rich)
  }
}

@MainActor @Test func pickerPlainUsesClickedCardAndRetainsOriginalHistoryFormat() async throws {
  let model = Model()
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let text = "中文\t42\r\n下一行\t007"
  let html = Data("<table><tr><td>中文</td></tr></table>".utf8)
  let clip = Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8),
    NSPasteboard.PasteboardType.html.rawValue: html]], title: "表格", source: "测试", size: text.utf8.count + html.count)
  let other = Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data("x".utf8)]],
    title: "x", source: "测试", size: 1)
  model.history.entries = [other, clip]
  var closed = false
  let session = PickerSession(model: model, target: nil, copy: { item, format in
    model.writeForPaste(item, format: format, to: board)
  }) { closed = true }
  await session.refresh(session.request)
  session.use(1, expected: ClipVersion(clip), plain: true)
  #expect(closed)
  #expect(board.string(forType: .string) == text)
  #expect(board.data(forType: .html) == nil)
  #expect(model.history.entries.first?.id == clip.id)
  #expect(model.history.entries.first?.parts.first?[NSPasteboard.PasteboardType.html.rawValue] == html)
}
