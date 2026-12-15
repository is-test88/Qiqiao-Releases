import AppKit
import Foundation
import Testing

@testable import Qiqiao

@Test func nativeColorRequiresFourBytesAndKeepsUnpremultipliedAlpha() {
  for count in [0, 1, 2, 3, 5, 1024] {
    #expect(NativeClipColor(rgba: Data(repeating: 0, count: count)) == nil)
  }
  let bytes = Data([42, 0x02, 0xab, 0x9f, 0x80])
  #expect(NativeClipColor(rgba: bytes.dropFirst())?.hex == "#02AB9F80")
  #expect(NativeClipColor(rgba: Data([0x1a, 0, 0xfc, 255]))?.hex == "#1A00FC")
  #expect(NativeClipColor(rgba: Data([255, 0, 127, 0]))?.hex == "#FF007F00")
}

@MainActor @Test func nativeColorReadsAppKitPasteboardColorsAndConvertsToSRGB() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let samples: [NSColor] = [
    .init(srgbRed: 1, green: 0.5, blue: 0, alpha: 0.5),
    .init(displayP3Red: 1, green: 0.5, blue: 0.2, alpha: 1),
    .init(deviceWhite: 0.5, alpha: 1), .black, .clear, .labelColor,
    .init(deviceCyan: 0.1, magenta: 0.2, yellow: 0.3, black: 0.1, alpha: 1),
  ]
  for color in samples {
    board.clearContents()
    try #require(board.writeObjects([color]))
    let raw = try #require(board.data(forType: .color))
    let result = try #require(NativeClipColor.read(raw))
    let rgb = try #require(NSColor(from: board)?.usingColorSpace(.sRGB))
    let values = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent]
    #expect(result.rgba == Data(values.map { UInt8(($0 * 255).rounded()) }))
  }
}

@MainActor @Test func nativeColorRebuildsPasteboardCompatibleSRGBFromStoredBytes() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  for alpha: UInt8 in [0, 1, 63, 127, 128, 192, 254, 255] {
    let sample = try #require(NativeClipColor(rgba: Data([0x01, 0x73, 0xba, alpha])))
    let data = try #require(sample.encoded())
    #expect(data.count <= 65536 && data.starts(with: "bplist00".utf8))
    board.clearContents()
    try #require(board.setData(data, forType: .color))
    let restored = try #require(NSColor(from: board))
    #expect(restored.colorSpace == .sRGB)
    #expect(NativeClipColor.read(data) == sample)
    #expect(abs(restored.alphaComponent - CGFloat(alpha) / 255) < 0.00001)
  }
}

@MainActor @Test func nativeColorRejectsNonColorsImagesOversizeAndTruncatedArchives() throws {
  let sample = try #require(NativeClipColor(rgba: Data([255, 127, 0, 128])))
  let good = try #require(sample.encoded())
  let pattern = NSColor(patternImage: NSImage(size: NSSize(width: 2, height: 2)))
  let patternBytes = try NSKeyedArchiver.archivedData(withRootObject: pattern, requiringSecureCoding: true)
  let text = try NSKeyedArchiver.archivedData(withRootObject: "#FF7F0080", requiringSecureCoding: true)
  for bad in [
    Data(), Data("bplist00".utf8), Data("plain text".utf8), patternBytes, text,
    Data(good.dropLast()), Data(good.prefix(good.count / 2)), good + Data(repeating: 0, count: 65537),
  ] {
    #expect(NativeClipColor.read(bad) == nil)
  }
}

@MainActor @Test func nativeColorRejectsInvalidNumericComponentsBeforeConversion() throws {
  let sample = NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 0.5)
  let good = try NSKeyedArchiver.archivedData(withRootObject: sample, requiringSecureCoding: true)
  var archive = try #require(
    PropertyListSerialization.propertyList(from: good, format: nil) as? [String: Any])
  var objects = try #require(archive["$objects"] as? [Any])
  let index = try #require(objects.firstIndex { ($0 as? [String: Any])?["NSRGB"] != nil })
  var record = try #require(objects[index] as? [String: Any])
  for invalid in ["", "1 0", "nan 0 0", "0 0 inf", "0 -1 0", "0 0 0 1.2", "1 1 1 1 1"] {
    record["NSRGB"] = Data(invalid.utf8)
    objects[index] = record
    archive["$objects"] = objects
    let bytes = try PropertyListSerialization.data(fromPropertyList: archive, format: .binary, options: 0)
    #expect(NativeClipColor.read(bytes) == nil)
  }
}

@MainActor @Test func nativeColorAllAlphaValuesSurviveReconstructionAndConflictChecks() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  var maxDelta = 0
  for alpha in 0...255 {
    let bytes = Data([0xAF, UInt8(255 - alpha), 0x6C, UInt8(alpha)])
    let part = try #require(Clip.nativeColorPart(bytes))
    let writer = try #require(Clip.writer(for: part))
    board.clearContents()
    try #require(board.writeObjects([writer]))
    let clip = try #require(Clip.read(board, source: "color-fixture"))
    let restored = try #require(clip.parts.first?[Clip.nativeColorTag])
    try #require(restored.count == 4)
    for (a, b) in zip(bytes, restored) { maxDelta = max(maxDelta, abs(Int(a) - Int(b))) }
    let raw = try #require(board.data(forType: .color))
    let text = try #require(clip.plainText)
    for wrong in [text.lowercased(), text + " ", "#000000"] {
      let invalid = NSPasteboardItem()
      try #require(invalid.setData(raw, forType: .color))
      try #require(invalid.setString(wrong, forType: .string))
      board.clearContents()
      try #require(board.writeObjects([invalid]))
      try #require(Clip.read(board, source: "color-fixture") == nil)
    }
  }
  #expect(maxDelta == 0)
  print("native-color alpha=256 maxDelta=\(maxDelta) conflictingRejected=768")
}
