import CoreGraphics
import Foundation
import Testing

@testable import Qiqiao

// Top-left physical pixels. The two sources differ only inside the intended mask.
private func selectionSample(expanded: Bool, secret: CGFloat) throws -> CGImage {
  let w = expanded ? 1024 : 256
  let h = expanded ? 512 : 128
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let context = try #require(
    CGContext(
      data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.setFillColor(gray: 1, alpha: 1)
  context.fill(CGRect(x: 0, y: 0, width: w, height: h))
  context.translateBy(x: expanded ? 64 : 0, y: CGFloat(h) - (expanded ? 48 : 0))
  context.scaleBy(x: 1, y: -1)
  context.setFillColor(gray: secret, alpha: 1)
  context.fill(CGRect(x: 32, y: 24, width: 64, height: 48))
  // An unmasked stripe makes removal of the mosaic observable.
  context.setFillColor(gray: 0, alpha: 1)
  context.fill(CGRect(x: 12, y: 16, width: 2, height: 60))
  return try #require(context.makeImage())
}

private func checkedSelectionPixels(_ frame: EditorFrame, history: MarkHistory) async throws -> Data {
  let review = EditorFrame(
    image: frame.image, area: frame.area, shadow: false, history: history, caption: "", selected: nil)
  let rendered = await SelectionReview.composite(review)
  let image = try #require(rendered)
  try #require(image.width == 1024 && image.height == 512)
  try #require(image.bitsPerPixel == 32 && image.bytesPerRow == 4096)
  let buffer = try #require(image.dataProvider?.data)
  let data = buffer as Data
  // Independent of Mark.bounds: (32,24)..<(96,72) + (64,48), with a one-pixel rim.
  let blackRow = Data(Array(repeating: [UInt8(0), 0, 0, 255], count: 66).joined())
  let opaque = (71..<121).allSatisfy { y in
    let offset = y * image.bytesPerRow + 95 * 4
    return data[offset..<(offset + blackRow.count)].elementsEqual(blackRow)
  }
  #expect(opaque)
  return data
}

@Test func expandedSelectionKeepsCoversAboveAnnotationsAfterUndoRedo() async throws {
  let screen = CGRect(x: 0, y: 0, width: 512, height: 256)
  let display = ShotDisplay(id: 9, frame: screen, quartz: screen, scale: 2)
  let old = try ShotArea(CGRect(x: 32, y: 168, width: 128, height: 64), on: display)
  let new = try ShotArea(screen, on: display)
  func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x / 256, y: y / 128) }
  var original = MarkHistory()
  original.change { $0.append(Mark(ink: .redact, points: [point(32, 24), point(96, 72)])) }
  original.change { $0.append(Mark(ink: .mosaic, points: [point(8, 8), point(200, 96)])) }
  // The line crosses both covers but extends beyond the mosaic on the right.
  original.change { $0.append(Mark(ink: .line, points: [point(16, 48), point(230, 48)])) }
  original.undo()  // Move a past, present and future frame together.

  func samples(_ secret: CGFloat) async throws -> [Data] {
    let before = EditorFrame(
      image: try selectionSample(expanded: false, secret: secret), area: old, shadow: false,
      history: original, caption: "", selected: nil)
    let after = try await before.replacing(
      with: selectionSample(expanded: true, secret: secret), on: new, shadow: false)
    var history = after.history
    let overlap = try await checkedSelectionPixels(after, history: history)
    history.undo()
    let maskOnly = try await checkedSelectionPixels(after, history: history)
    #expect(!maskOnly.elementsEqual(overlap))
    history.redo()
    let restored = try await checkedSelectionPixels(after, history: history)
    #expect(restored.elementsEqual(overlap))
    history.redo()
    #expect(history.marks.last?.strokeReference == 2)
    let crossing = try await checkedSelectionPixels(after, history: history)
    #expect(!crossing.elementsEqual(overlap))
    let coveredLine = (96 * 4096 + 80 * 4)..<(96 * 4096 + 240 * 4)
    #expect(crossing[coveredLine].elementsEqual(overlap[coveredLine]))
    history.undo()
    let returned = try await checkedSelectionPixels(after, history: history)
    #expect(returned.elementsEqual(overlap))
    return [overlap, maskOnly, crossing]
  }

  let dark = try await samples(0)
  let light = try await samples(1)
  // Check the whole frame, including mosaic cells that straddle the mask boundary.
  #expect(dark.elementsEqual(light))
}
