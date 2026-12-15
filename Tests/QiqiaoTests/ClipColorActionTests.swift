import AppKit
import Testing

@testable import Qiqiao

private typealias ColorTag = NSPasteboard.PasteboardType

private func colorActionClip(_ part: Clip.Part) -> Clip {
  Clip(
    parts: [part], title: "测试", source: "synthetic",
    size: part.values.reduce(0) { $0 + $1.count })
}

private func colorSelection(_ rows: [Clip]) throws -> ClipBatch.Selection {
  var batch = ClipBatch()
  batch.selectAll(rows)
  return try batch.resolve(in: History(entries: Array(rows.reversed())), visible: rows)
}

@Test @MainActor func nativeColorActionsKeepOrderAndPlainFallback() throws {
  let part = try #require(Clip.nativeColorPart(Data([170, 187, 204, 128])))
  let text = colorActionClip([ColorTag.string.rawValue: Data("说明".utf8)])
  let selection = try colorSelection([colorActionClip(part), text, colorActionClip(part)])
  let original = try selection.combined(plain: false)
  #expect(original.parts == [part, text.parts[0], part])
  #expect(original.size == 26 + text.size)
  let plain = try selection.combined(plain: true)
  let expected = Data("#AABBCC80\n说明\n#AABBCC80".utf8)
  #expect(plain.parts == [[ColorTag.string.rawValue: expected]])
  #expect(plain.size == expected.count)

  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let writers = ClipDrag.writers(for: original)
  try #require(writers.count == 3)
  #expect(writers[0].types == [.color, .string])
  #expect(writers[1].types == [.string])
  #expect(writers[2].types == [.color, .string])
  try #require(board.writeObjects(writers))
  #expect(Clip.read(board, source: "synthetic")?.parts == original.parts)
}

@Test func nativeColorDraftUpdatesBytesAndSupportsTextAndUndo() throws {
  let part = try #require(Clip.nativeColorPart(Data([0, 12, 255, 255])))
  var draft = try #require(ClipDraft(colorActionClip(part)))
  #expect(draft.isColor && draft.text == "#000CFF")
  draft.replace("rgba(1, 2, 255, 0.5)")
  let edited = try #require(draft.output)
  #expect(edited.parts.first?[Clip.nativeColorTag] == Data([1, 2, 255, 128]))
  #expect(edited.plainText == "#0102FF80" && edited.size == 13)
  draft.replace("普通文本")
  #expect(!draft.isColor && draft.issue == nil)
  #expect(draft.colorNotice?.contains("纯文本") == true)
  #expect(draft.output?.parts == [[ColorTag.string.rawValue: Data("普通文本".utf8)]])
  draft.undo()
  #expect(draft.output?.parts == edited.parts)
  draft.reset()
  #expect(draft.output?.parts == [part])
  draft.isColor = false
  #expect(draft.output?.parts == [[ColorTag.string.rawValue: Data("#000CFF".utf8)]])
  let text = colorActionClip([ColorTag.string.rawValue: Data("#123".utf8)])
  var literal = try #require(ClipDraft(text))
  literal.replace("#abc")
  #expect(literal.output?.parts == [[ColorTag.string.rawValue: Data("#abc".utf8)]])
}

@Test @MainActor func malformedColorRefusesEntireAction() throws {
  let bytes = Data([1, 2, 3, 255])
  let string = ColorTag.string.rawValue
  let good = colorActionClip([string: Data("说明".utf8)])
  let badParts: [Clip.Part] = [
    [Clip.nativeColorTag: bytes],
    [Clip.nativeColorTag: Data([1]), string: Data("#010203".utf8)],
    [Clip.nativeColorTag: bytes, string: Data("#010204".utf8)],
    [ColorTag.color.rawValue: bytes, string: Data("#010203".utf8)],
  ]
  for part in badParts {
    let bad = colorActionClip(part)
    #expect(!ClipDraft.supports(bad))
    let selection = try colorSelection([good, bad])
    for plain in [true, false] {
      #expect(throws: ClipBatch.Failure.unavailable) { try selection.combined(plain: plain) }
    }
    #expect(ClipDrag.writers(for: bad).isEmpty)
  }
}
