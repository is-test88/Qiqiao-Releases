import CoreGraphics
import Foundation
import Testing

@testable import Qiqiao

// Coordinates are physical pixels from the top left of a secondary Retina display.
private func migrationArea(
  x: Int = 201, y: Int = 121, w: Int = 1024, h: Int = 512,
  id: UInt32 = 13, scale: CGFloat = 2
) throws -> ShotArea {
  let frame = CGRect(x: -1920, y: 90, width: 1920, height: 1080)
  let display = ShotDisplay(
    id: id, frame: frame, quartz: frame.offsetBy(dx: 0, dy: -180), scale: scale)
  return try ShotArea(
    CGRect(
      x: CGFloat(x) / scale, y: frame.height - CGFloat(y + h) / scale,
      width: CGFloat(w) / scale, height: CGFloat(h) / scale),
    on: display)
}

@Test func migrationBackToFormerWidthUsesNewCanvasAndKeepsMaskPixels() throws {
  let old = try migrationArea(w: 400, h: 200)
  let new = try migrationArea(w: 500, h: 200)
  let move = try ShotMigration(from: old, to: new, oldShadow: false, newShadow: false)
  let initial = CGRect(origin: .zero, size: move.sourceSize)
  let expanded = CGRect(origin: .zero, size: move.targetSize)
  let mask = Mark(ink: .redact, points: [.init(x: 0.5, y: 0.2), .init(x: 0.55, y: 0.6)])
  var history = try move.migrate(MarkHistory(marks: [mask]).forEditor(content: initial.size, padding: 0))
  history.reframe(from: expanded, to: initial)
  let c = try #require(CGContext(data: nil, width: 500, height: 200, bitsPerComponent: 8,
    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  c.setFillColor(gray: 1, alpha: 1)
  c.fill(expanded)
  let image = try #require(c.makeImage())
  for expected in [initial, expanded, initial] {
    let crop = EditorCrop(image, rect: history.crop)
    #expect(crop.rect == expected)
    let visible = try #require(crop.visible)
    let output = try #require(Flatten.image(visible, marks: history.marks))
    let bytes = try #require(output.dataProvider?.data) as Data
    let pixel = 70 * output.bytesPerRow + 210 * 4
    #expect(bytes[pixel] == 0 && bytes[pixel + 1] == 0 && bytes[pixel + 2] == 0 && bytes[pixel + 3] == 255)
    if expected == expanded { history.redo() } else { history.undo() }
  }
}

@Test func migrationDoesNotExposeClippedInkByHitTestingOrReselection() throws {
  let old = try migrationArea(w: 400, h: 200)
  let new = try migrationArea(w: 400, h: 300)
  let move = try ShotMigration(from: old, to: new, oldShadow: true, newShadow: true)
  let below = Mark(ink: .label, points: [.init(x: 0.4, y: 1.06)], caption: "私密")
  let crossing = Mark(ink: .mosaic, points: [.init(x: 0.2, y: 0.9), .init(x: 0.3, y: 1.09)])
  let input = MarkHistory(marks: [below, crossing]).forEditor(content: CGSize(width: 400, height: 200), padding: 40)
  for (history, size) in [(input, move.sourceSize), (try move.migrate(input), move.targetSize)] {
    #expect(history.selection(at: .init(x: 201, y: 253), size: size, tolerance: 6) == nil)
    #expect(history.selection(at: .init(x: 133, y: 250), size: size, tolerance: 6) == nil)
    let mask = try #require(history.marks.first(where: { $0.ink == .mosaic }))
    #expect(mask.coverage(in: size).maxY == 240)
    #expect(mask.handle(at: .init(x: 160, y: 258), size: size, radius: 6) == nil)
    #expect(mask.shifted(.init(width: 0, height: 100), size: size).points == mask.points)
  }
}

@Test func migrationCoalescesSubpixelNoiseWithoutDroppingRealUndoSteps() throws {
  let outer = CGRect(x: 0, y: 0, width: 300, height: 160)
  let inner = CGRect(x: 0, y: 0, width: 299, height: 160)
  let mask = Mark(ink: .redact, points: [.init(x: 86.0 / 300, y: 0.3), .init(x: 0.6, y: 0.6)])
  var history = MarkHistory()
  history.change { $0.append(mask) }
  history.reframe(from: outer, to: inner)
  var editor = history.forEditor(content: inner.size, padding: 40)
  editor.undo()
  #expect(editor.marks.isEmpty && !editor.canUndo)
  editor.redo()
  #expect(editor.marks.count == 1 && !editor.canRedo)
}

@Test func migrationPreservesPixelsStyleAndHistory() throws {
  let old = try migrationArea()
  let new = try migrationArea(x: 101, y: 51, w: 1600, h: 1000)
  let move = try ShotMigration(from: old, to: new, oldShadow: false, newShadow: false)
  var history = MarkHistory()
  let line = Mark(
    ink: .line, points: [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.5, y: 0.5)],
    pigment: .blue, weight: 1.7, opacity: 50)
  history.change { $0.append(line) }
  history.change { $0.append(Mark(ink: .number, points: [CGPoint(x: 0.6, y: 0.7)])) }
  history.change { $0[0].pigment = .green }
  history.undo()
  var mapped = try move.migrate(history)
  let moved = try #require(mapped.marks.first)
  #expect(moved.points.first == CGPoint(x: 356.0 / 1600, y: 198.0 / 1000))
  #expect(moved.style == line.style)
  #expect(moved.thickness(move.targetSize) == line.thickness(move.sourceSize))
  #expect(mapped.canUndo && mapped.canRedo)
  mapped.redo()
  #expect(mapped.marks.first?.pigment == .green)
  mapped.undo()
  #expect(mapped.marks.last?.caption == "1")
  mapped.undo()
  #expect(mapped.marks == [moved])
  mapped.undo()
  #expect(mapped.marks.isEmpty)
  #expect(history.marks.first == line)
  #expect(history.canRedo)
}

@Test func migrationMovesMasksAndMosaicsThroughShadowMargins() throws {
  let area = try migrationArea()
  let add = try ShotMigration(from: area, to: area, oldShadow: false, newShadow: true)
  let remove = try ShotMigration(from: area, to: area, oldShadow: true, newShadow: false)
  let pair = [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.75)]
  var history = MarkHistory()
  history.change { $0 = [Mark(ink: .redact, points: pair), Mark(ink: .mosaic, points: pair)] }
  let result = try add.migrate(history)
  #expect(add.targetSize == CGSize(width: 1104, height: 592))
  #expect(result.marks.map(\.ink) == [.redact, .mosaic])
  for mark in result.marks {
    let first = try #require(mark.points.first)
    #expect(abs(first.x * add.targetSize.width - 296) < 0.000001)
    #expect(abs(first.y * add.targetSize.height - 168) < 0.000001)
  }
  let restored = try remove.migrate(result)
  for mark in restored.marks {
    let last = try #require(mark.points.last)
    #expect(abs(last.x - 0.75) < 0.000001)
    #expect(abs(last.y - 0.75) < 0.000001)
  }
}

@Test func migrationRefusesLostMarksInAnyFrame() throws {
  let old = try migrationArea()
  let cut = try migrationArea(x: 301, w: 924)
  let move = try ShotMigration(from: old, to: cut, oldShadow: false, newShadow: true)
  // A source mark at x=80 would still be in the target shadow but no longer cover content.
  let mark = Mark(
    ink: .redact, points: [CGPoint(x: 80.0 / 1024, y: 0.2), CGPoint(x: 0.6, y: 0.5)])
  var history = MarkHistory()
  history.change { $0.append(mark) }
  #expect(throws: ShotMigration.Failure.outsideSelection) { try move.migrate(history) }
  history.undo()
  #expect(throws: ShotMigration.Failure.outsideSelection) { try move.migrate(history) }
  history.redo()
  history.change { $0.removeAll() }
  #expect(throws: ShotMigration.Failure.outsideSelection) { try move.migrate(history) }
  history.undo()
  #expect(history.marks == [mark])
}

@Test func migrationRejectsCroppedCaptionAndForeignDisplays() throws {
  let old = try migrationArea()
  let cut = try migrationArea(w: 800)
  let move = try ShotMigration(from: old, to: cut, oldShadow: false, newShadow: false)
  var history = MarkHistory()
  history.change {
    $0.append(Mark(ink: .label, points: [CGPoint(x: 799.0 / 1024, y: 0.5)], caption: "Wide"))
  }
  #expect(throws: ShotMigration.Failure.outsideSelection) { try move.migrate(history) }
  for other in [try migrationArea(id: 14), try migrationArea(scale: 1)] {
    #expect(throws: ShotMigration.Failure.displayChanged) {
      try ShotMigration(from: old, to: other, oldShadow: false, newShadow: false)
    }
  }
}
