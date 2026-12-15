import AppKit
import Testing

@testable import Qiqiao

@Test func explicitColorFormats() {
  let examples = [
    " #aB9\n": "#AABB99", "#00fa": "#0000FFAA", "#123456": "#123456",
    "#11223300": "#11223300", "RGB(255, 128, 0)": "#FF8000",
    "rgba(255, 128, 0, .5)": "#FF800080", "rgb(100% 50% 0% / 25%)": "#FF800040",
    "rgba(10%,20%,30%,100%)": "#1A334D",
  ]
  for (source, expected) in examples {
    #expect(ClipColor.parse(source)?.text(.hex) == expected)
  }
  for alpha in 0...255 {
    let color = EditorColor(red: 255, green: 0, blue: 42, alpha: alpha)
    for format in EditorColor.Format.allCases {
      #expect(ClipColor.parse(color.text(format)) == color)
    }
  }
}

@Test func colorDetectionRequiresWholeLiteral() {
  for invalid in [
    "123", "deadbeef", "red", "颜色 #fff", "#abc;", "#ab", "#12345", "#1234567",
    "#ggg", "rgb(256,0,0)", "rgb(-1,0,0)", "rgba(0,0,0,1.2)", "rgb(0,0,)",
    "rgb(10%,10,10)", "rgb(1,2,3,4)", "rgb(1 2 3 / 101%)", "rgb(nan,0,1)",
    "rgba(1,2,3)", "rgb(1 2 3 / 1/2)", "rgb(1. 0 0)", "rgb(1,2,3) then",
    "https://example.invalid/#abc", "rgb(1 2 3)\nrgb(1 2 3)",
  ] {
    #expect(ClipColor.parse(invalid) == nil)
  }
  let text = [NSPasteboard.PasteboardType.string.rawValue: Data("#fff".utf8)]
  var image = text
  image[NSPasteboard.PasteboardType.png.rawValue] = Data([0])
  for parts in [[image], [text, text]] {
    let item = Clip(parts: parts, title: "#fff", source: "synthetic", size: 8)
    #expect(ClipColor.detect(item) == nil)
  }
}

@Test @MainActor func colorDraftEditsStayLocalUntilCopy() throws {
  let parts = [[NSPasteboard.PasteboardType.string.rawValue: Data("#abcd".utf8)]]
  var item = Clip(parts: parts, title: "#abcd", source: "synthetic", size: 5)
  item.pinned = true
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let version = board.changeCount
  var draft = try #require(ClipDraft(item))
  #expect(draft.isColor && draft.colorFormat == .hex)
  draft.formatColor(.rgb)
  let color = try #require(draft.color)
  let modified = ClipColor.Channel.red.setting(999, in: color)
  #expect(modified.text(.hex) == "#FFBBCCDD")
  draft.replace(modified.text(draft.colorFormat))
  draft.undo()
  #expect(draft.color == color)
  draft.replace("#ab")
  #expect(draft.output == nil && draft.issue != nil)
  draft.reset()
  #expect(draft.text == "#abcd")
  draft.formatColor(.hex)
  let output = try #require(draft.output)
  #expect(board.changeCount == version)
  #expect(output.restore(to: board))
  #expect(board.string(forType: .string) == "#AABBCCDD")
  #expect(item.pinned && item.parts == parts && output.id != item.id)
}
