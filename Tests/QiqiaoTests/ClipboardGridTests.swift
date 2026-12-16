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
