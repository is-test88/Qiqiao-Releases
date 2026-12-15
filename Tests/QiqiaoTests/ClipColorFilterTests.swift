import AppKit
import Testing

@testable import Qiqiao

private func colorRecord(_ parts: [Clip.Part]) -> Clip {
  Clip(
    parts: parts, title: "示例", source: "测试",
    size: parts.flatMap { $0.values }.reduce(0) { $0 + $1.count })
}

@Test func nativeColorClassificationAndTransparency() throws {
  for alpha: UInt8 in [0, 1, 128, 254, 255] {
    let rgba = Data([0, 244, 119, 53, alpha]).dropFirst()
    let part = try #require(Clip.nativeColorPart(rgba))
    let record = colorRecord([part])
    let expected = EditorColor(red: 244, green: 119, blue: 53, alpha: Int(alpha))
    #expect(ClipColor.detect(record) == expected)
    #expect(ClipKind.color.includes(record))
    #expect(!ClipKind.text.includes(record))
    #expect(record.plainText == expected.text(.hex))
    #expect(!ClipKind.image.includes(record))
  }
}

@Test func malformedNativeColorNeverFallsBackToHex() throws {
  let text = NSPasteboard.PasteboardType.string.rawValue
  let native = Clip.nativeColorTag
  let part = try #require(Clip.nativeColorPart(Data([244, 119, 53, 191])))
  let bad: [Clip.Part] = [
    [native: Data([244, 119, 53]), text: Data("#F47735BF".utf8)],
    [native: Data([244, 119, 53, 191])],
    part.merging([text: Data("#F47735FF".utf8)]) { _, new in new },
    part.merging([text: Data("#f47735bf".utf8)]) { _, new in new },
    part.merging([NSPasteboard.PasteboardType.rtf.rawValue: Data([0])]) { _, new in new },
    [NSPasteboard.PasteboardType.color.rawValue: Data([0]), text: Data("#FFF".utf8)],
  ]
  for invalid in bad {
    let record = colorRecord([invalid])
    #expect(ClipColor.detect(record) == nil)
    #expect(!ClipKind.color.includes(record))
  }
}

@Test func colorFilterMatchesIndividualPartsWithoutRelabelingWholeRecord() throws {
  let text = NSPasteboard.PasteboardType.string.rawValue
  let css = [text: Data("rgba(2, 3, 4, .5)".utf8)]
  let prose = [text: Data("主题色 #abc".utf8)]
  let native = try #require(Clip.nativeColorPart(Data([1, 2, 3, 255])))
  #expect(ClipKind.color.includes(colorRecord([css])))
  #expect(ClipKind.text.includes(colorRecord([css])))
  #expect(!ClipKind.color.includes(colorRecord([prose])))
  let group = colorRecord([prose, native])
  #expect(ClipColor.detect(group) == nil)
  #expect(ClipKind.multiple.includes(group))
  #expect(ClipKind.text.includes(group))
  #expect(ClipFilter(kind: .color, source: "测试").accepts(group, during: nil))
  #expect(!ClipFilter(kind: .color, source: "其他").accepts(group, during: nil))
}
