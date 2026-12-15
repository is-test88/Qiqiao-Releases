import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Qiqiao

private let canvas = CGSize(width: 256, height: 192)

private func stroke(_ ink: Ink, _ points: [CGPoint]) -> Mark {
  Mark(
    ink: ink, points: points.map { CGPoint(x: $0.x / canvas.width, y: $0.y / canvas.height) },
    pigment: .blue, weight: 1.7)
}

private func png(_ source: CGImage, _ history: MarkHistory) async throws -> CGImage {
  let data = try await EditorExport.encode(
    source, marks: history.marks, options: ShelfImages(format: .png))
  let decoder = try #require(CGImageSourceCreateWithData(data as CFData, nil))
  #expect(CGImageSourceGetType(decoder) as String? == UTType.png.identifier)
  let image = try #require(CGImageSourceCreateImageAtIndex(decoder, 0, nil))
  #expect(image.width == source.width && image.height == source.height)
  return image
}

private func sample(_ image: CGImage, _ point: CGPoint) throws -> EditorColor {
  try #require(EditorColor.sample(image, at: point, in: canvas, marks: []))
}

@Test(arguments: [Ink.box, .ellipse, .line, .arrow, .pen])
func editorStrokeSelectionMoveUndoAndExport(_ ink: Ink) async throws {
  let context = try #require(
    CGContext(
      data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.clear(CGRect(origin: .zero, size: canvas))
  let source = try #require(context.makeImage())
  let mark: Mark
  let painted: [CGPoint]
  let clear: [CGPoint]
  let wings = [CGPoint(x: 181.5, y: 42.5), CGPoint(x: 181.5, y: 53.5)]
  let ends = [CGPoint(x: 32, y: 48), CGPoint(x: 192, y: 48)]
  switch ink {
  case .box, .ellipse:
    mark = stroke(ink, [CGPoint(x: 192, y: 96), CGPoint(x: 32, y: 32)])
    let corner = CGPoint(x: 32, y: 32)
    painted = [CGPoint(x: 112, y: 32), CGPoint(x: 192, y: 64)] + (ink == .box ? [corner] : [])
    clear = [CGPoint(x: 112, y: 64)] + (ink == .ellipse ? [corner] : [])
  case .line, .arrow:
    mark = stroke(ink, ends)
    painted = [CGPoint(x: 112, y: 48)] + (ink == .arrow ? wings : [])
    clear = [CGPoint(x: 42, y: 54)] + (ink == .line ? wings : [])
  case .pen:
    mark = stroke(ink, [ends[0], CGPoint(x: 112, y: 96), ends[1]])
    painted = [CGPoint(x: 72, y: 72), CGPoint(x: 152, y: 72), CGPoint(x: 112, y: 96)]
    clear = [CGPoint(x: 112, y: 48)]
  default: throw CocoaError(.coderInvalidValue)
  }

  var history = MarkHistory()
  history.change { $0.append(mark) }
  let original = try await png(source, history)
  for point in painted {
    #expect(history.selection(at: point, size: canvas, tolerance: 0) == 0)
    let color = try sample(original, point)
    #expect(color.alpha >= 245 && color.blue > 220 && color.red < 40)
    let half = CGSize(width: canvas.width / 2, height: canvas.height / 2)
    let preview = EditorColor.sample(
      source, at: CGPoint(x: point.x / 2, y: point.y / 2), in: half, marks: history.marks)
    #expect(color == preview)
  }
  for point in clear {
    #expect(history.selection(at: point, size: canvas, tolerance: 0) == nil)
    #expect(try sample(original, point).alpha == 0)
  }

  let anchor = try #require(painted.first)
  let selected = try #require(history.selection(at: anchor, size: canvas, tolerance: 5))
  let delta = CGSize(width: 0, height: 72)
  history.change { $0[selected] = mark.shifted(delta, size: canvas) }
  let moved = try await png(source, history)
  history.undo()
  #expect(history.marks == [mark] && history.canRedo)
  let undone = try await png(source, history)
  history.redo()
  #expect(!history.canRedo)
  let redone = try await png(source, history)
  for point in painted {
    let destination = CGPoint(x: point.x, y: point.y + delta.height)
    let color = try sample(original, point)
    for frame in [moved, redone] {
      #expect(try sample(frame, point).alpha == 0)
      #expect(try sample(frame, destination) == color)
    }
    #expect(try sample(undone, point) == color)
    #expect(try sample(undone, destination).alpha == 0)
    #expect(try sample(source, point).alpha == 0)
  }
}

@Test func editorArrowWingSelectionRespectsRedactionAndCanvasBounds() {
  let arrow = stroke(.arrow, [CGPoint(x: 32, y: 48), CGPoint(x: 192, y: 48)])
  let mask = stroke(.redact, [CGPoint(x: 178, y: 39), CGPoint(x: 185, y: 45)])
  var history = MarkHistory()
  history.change { $0 = [mask, arrow] }
  #expect(history.selection(at: CGPoint(x: 181.5, y: 42.5), size: canvas, tolerance: 0) == 0)
  #expect(history.selection(at: CGPoint(x: 181.5, y: 53.5), size: canvas, tolerance: 0) == 1)
  let shifted = arrow.shifted(CGSize(width: 0, height: -200), size: canvas)
  #expect(shifted.points[0].y > 0)
  #expect(abs(shifted.bounds(canvas).minY) < 0.001)
}

@Test func editorLargeArrowWingsRespondAtNormalClickTolerance() {
  let size = CGSize(width: 2048, height: 1024)
  let arrow = Mark(
    ink: .arrow, points: [CGPoint(x: 0.125, y: 0.25), CGPoint(x: 0.75, y: 0.25)],
    weight: 1.7)
  var history = MarkHistory()
  history.change { $0 = [arrow] }
  for y in [243, 269] {
    #expect(history.selection(at: CGPoint(x: 1512, y: y), size: size, tolerance: 5) == 0)
    #expect(history.selection(at: CGPoint(x: 1000, y: y), size: size, tolerance: 5) == nil)
  }
}

@Test func arrowHasReadableHeadAndTaperedShaft() {
  let start = CGPoint(x: 10, y: 45)
  let end = CGPoint(x: 126, y: 45)
  let path = Mark.arrowPath(from: start, to: end, line: 2)
  #expect(path.boundingBoxOfPath.width == 116)
  #expect(path.boundingBoxOfPath.height >= 32)
  #expect(path.contains(CGPoint(x: 100, y: 60)))
  #expect(path.contains(CGPoint(x: 90, y: 50)))
  #expect(!path.contains(CGPoint(x: 20, y: 50)))
  #expect(Mark.arrowPath(from: start, to: start, line: 2).isEmpty)
  let short = Mark.arrowPath(from: start, to: CGPoint(x: 10, y: 37), line: 9)
  #expect(short.boundingBoxOfPath.height == 8)
  #expect(short.boundingBoxOfPath.width < 8)
}
