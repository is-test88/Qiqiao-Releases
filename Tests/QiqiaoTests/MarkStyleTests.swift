import AppKit
import Testing

@testable import Qiqiao

@Test func markStyleStoresOnlyToolDefaultsAndResetsIndividually() throws {
  let pen = MarkStyle(pigment: .green, weight: 1.7, percent: 75)
  let high = MarkStyle(pigment: .blue, percent: 50)
  let stored = high.saving(.highlight, in: pen.saving(.pen, in: Data()))
  #expect(MarkStyle.load(.highlight, from: stored) == high)
  #expect(MarkStyle.load(.pen, from: stored) == pen)
  #expect(MarkStyle.load(.line, from: stored) == MarkStyle())
  let reset = MarkStyle.standard(.highlight).saving(.highlight, in: stored)
  #expect(MarkStyle.load(.highlight, from: reset) == MarkStyle(pigment: .yellow, percent: 38))
  #expect(MarkStyle.load(.pen, from: reset) == pen)
  #expect(MarkStyle.load(.redact, from: stored) == MarkStyle(pigment: .white))
  #expect(MarkStyle.load(.redact, from: pen.saving(.redact, in: stored)) == MarkStyle(pigment: pen.pigment))
  #expect(pen.saving(.mosaic, in: stored) == stored)
  #expect(MarkStyle.load(.line, from: Data([0, 1])) == MarkStyle())
  let bad = try JSONEncoder().encode([Ink.highlight.rawValue: MarkStyle(weight: -1, percent: 0)])
  #expect(MarkStyle.load(.highlight, from: bad) == MarkStyle.standard(.highlight))
}

@Test func markStyleHistoryRestoresAllAttributes() {
  var history = MarkHistory()
  let initial = Mark(ink: .arrow, points: [.zero, .init(x: 1, y: 1)])
  history.change { $0.append(initial) }
  let changed = MarkStyle(pigment: .blue, weight: 0.7, percent: 20)
  history.change { $0[0].style = changed }
  #expect(history.marks[0].style == changed)
  history.undo()
  #expect(history.marks == [initial])
  history.redo()
  #expect(history.marks[0].style == changed)
}

@Test func markOpacityMatchesSampleAndForcesOpaqueMasks() throws {
  let c = try #require(
    CGContext(
      data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  let size = CGSize(width: 64, height: 64)
  c.clear(CGRect(origin: .zero, size: size))
  let source = try #require(c.makeImage())
  let point = CGPoint(x: 32, y: 32)
  let region = [CGPoint.zero, CGPoint(x: 1, y: 1)]
  for level in MarkStyle.levels {
    let high = Mark(ink: .highlight, points: region, pigment: .yellow, opacity: level)
    let export = try #require(Flatten.image(source, marks: [high]))
    let sample = try #require(EditorColor.sample(source, at: point, in: size, marks: [high]))
    #expect(abs(sample.alpha - Int((Double(level) * 2.55).rounded())) <= 1)
    #expect(sample == EditorColor.sample(export, at: point, in: size, marks: []))
    let mask = Mark(ink: .redact, points: region, opacity: level)
    let covered = try #require(Flatten.image(source, marks: [mask, high]))
    let black = try #require(EditorColor.sample(covered, at: point, in: size, marks: []))
    #expect(black.text(.hex) == "#000000")
  }
  let number = Mark(ink: .number, points: [.init(x: 0.5, y: 0.5)], caption: "1", opacity: 50)
  let badge = try #require(Flatten.image(source, marks: [number]))
  for x in 28...36 {
    let pixel = try #require(
      EditorColor.sample(badge, at: CGPoint(x: x, y: 32), in: size, marks: []))
    #expect(abs(pixel.alpha - 128) <= 1)
  }
}
