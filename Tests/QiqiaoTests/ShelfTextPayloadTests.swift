import AppKit
import Testing

@testable import Qiqiao

private func textRTF(_ string: String) -> ShelfTextSource { .rtf(Data(string.utf8)) }

@Test func shelfTextPayloadPreservesWhitespaceAndOrderOnBackgroundWorker() async throws {
  let inputs: [ShelfTextSource] = [
    .text("  第一项\t"), .utf8(Data("\u{FEFF}🧑‍💻\n第二项".utf8)),
    textRTF(#"{\rtf1\ansi\b Three\b0}"#), .text("尾 "),
  ]
  let payload = try await Task.detached { try ShelfTextPayload.make(inputs, plain: true) }.value
  #expect(payload.text == "  第一项\t\n🧑‍💻\n第二项\nThree\n尾 ")
  #expect(payload.rtf == nil)
}

@Test func shelfTextPayloadRewritesVisibleStylesWithoutLinksOrDocumentMetadata() throws {
  let rich = textRTF(
    #"{\rtf1\ansi{\fonttbl\f0 Helvetica;}{\colortbl;\red255\green0\blue0;}{\info{\author PrivateAuthor}}\f0\fs32\cf1\ul Red\ulnone  {\field{\*\fldinst HYPERLINK "https://example.invalid/secret"}{\fldrslt Read}}}"#)
  let inputs: [ShelfTextSource] = [.text("Top"), rich, .utf8(Data("End".utf8))]
  let result = try ShelfTextPayload.make(inputs, plain: false)
  #expect(result.text == "Top\nRed Read\nEnd")
  let bytes = try #require(result.rtf)
  let raw = String(decoding: bytes, as: UTF8.self)
  #expect(!raw.contains("PrivateAuthor") && !raw.contains("example.invalid"))
  let decoded = try #require(NSAttributedString(rtf: bytes, documentAttributes: nil))
  try #require(decoded.string == result.text)
  let red = decoded.attributes(at: 4, effectiveRange: nil)
  let color = try #require((red[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB))
  // RTF color tables use calibrated RGB. Compare in the same color space as the input.
  guard case .rtf(let source) = rich else { throw CocoaError(.fileReadCorruptFile) }
  let original = try #require(NSAttributedString(rtf: source, documentAttributes: nil))
  let expected = try #require(
    (original.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)?
      .usingColorSpace(.sRGB))
  #expect(abs(color.redComponent - expected.redComponent) < 0.005)
  #expect(abs(color.greenComponent - expected.greenComponent) < 0.005)
  #expect(abs(color.blueComponent - expected.blueComponent) < 0.005)
  #expect((red[.font] as? NSFont)?.pointSize == 16)
  #expect(((red[.underlineStyle] as? NSNumber)?.intValue ?? 0) != 0)
  #expect(decoded.attribute(.link, at: 8, effectiveRange: nil) == nil)
  let plain = try ShelfTextPayload.make(inputs, plain: true)
  #expect(plain.text == result.text && plain.rtf == nil)
}

@Test func shelfTextPayloadRefusesInvalidUTF8BinaryAndInvisibleEntries() {
  let sources: [ShelfTextSource] = [
    .text(""), .text(" \t\n"), .text("\u{200B}\u{FEFF}"), .text("a\0b"),
    .text("a\u{FFFD}"), .text("a\u{FFFC}"), .text("a\u{FFFF}"),
    .utf8(Data([0xC3, 0x28])), .utf8(Data([0xEF, 0xBB, 0xBF])),
    .utf8(Data([0x41, 0x1B, 0x42])), .utf8(Data([0xFF, 0xFE, 0x41, 0])),
  ]
  for input in sources {
    #expect(throws: (any Error).self) {
      try ShelfTextPayload.make([.text("保留"), input], plain: true)
    }
  }
}

@Test func shelfTextPayloadRejectsEmbeddedObjectsAndMalformedRTFInBothModes() throws {
  let rejected = [
    "<html>hello</html>", "hello", #"{\rtf1\ansi Unclosed"#, #"{\rtf1 }"#,
    #"{\rtf1 Hello{\object{\*\objdata 00}}}"#, #"{\rtf1 Hello{\pict\pngblip 00}}"#,
    #"{\rtf1 Hello{\NeXTGraphic file.pdf}}"#, #"{\rtf1 Hello{\*\bin1 X}}"#,
    #"{\rtf1 Hello{\v hidden}}"#, #"{\rtf1 Hello}trailing"#,
  ]
  for value in rejected {
    for plain in [true, false] {
      #expect(throws: (any Error).self) {
        try ShelfTextPayload.make([textRTF(value)], plain: plain)
      }
    }
  }
  let literal = try ShelfTextPayload.make([textRTF(#"{\rtf1 Literal \\object \{ok\}}"#)], plain: true)
  #expect(literal.text == #"Literal \object {ok}"#)
}

@Test func shelfTextPayloadEnforcesCountsAndByteBudgetsIncludingSeparators() throws {
  let small = ShelfTextSource.text("字")
  let items = Array(repeating: small, count: 32)
  let full = try ShelfTextPayload.make(items, plain: true)
  #expect(full.text.split(separator: "\n").count == 32)
  #expect(throws: (any Error).self) { try ShelfTextPayload.make([], plain: true) }
  #expect(throws: (any Error).self) { try ShelfTextPayload.make(items + [small], plain: true) }
  let block = String(repeating: "a", count: 1024 * 1024)
  #expect(throws: (any Error).self) { try ShelfTextPayload.make([.text(block + "a")], plain: true) }
  let eight = Array(repeating: ShelfTextSource.text(block), count: 8)
  #expect(throws: (any Error).self) { try ShelfTextPayload.make(eight + [small], plain: true) }
  #expect(throws: (any Error).self) { try ShelfTextPayload.make(eight, plain: true) }
}

@Test func shelfTextPayloadHonorsCancellationBeforeDecoding() async {
  let cancelled = await Task.detached {
    withUnsafeCurrentTask { $0?.cancel() }
    do {
      _ = try ShelfTextPayload.make([.text("文字")], plain: false)
      return false
    } catch is CancellationError { return true }
    catch { return false }
  }.value
  #expect(cancelled)
}
