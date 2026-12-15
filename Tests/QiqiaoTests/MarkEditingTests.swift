import Foundation
import Testing

@testable import Qiqiao

@Test func moveAndHit() {
  let size = CGSize(width: 200, height: 100)
  let box = Mark(ink: .box, points: [.init(x: 0.2, y: 0.1), .init(x: 0.6, y: 0.7)])
  #expect(box.hit(.init(x: 40, y: 30), size: size, tolerance: 2))
  #expect(!box.hit(.init(x: 65, y: 40), size: size, tolerance: 2))
  let moved = box.shifted(.init(width: -200, height: 500), size: size)
  #expect(moved.bounds(size).minX == 0)
  #expect(moved.bounds(size).maxY == 100)
  #expect(abs(moved.bounds(size).width - 80) < 0.01)
}
@Test func undoRenumbersAndBranches() {
  var h = MarkHistory()
  let badge = Mark(ink: .number, points: [.zero])
  h.change { $0 = [badge, badge] }
  h.change { $0.removeFirst() }
  #expect(h.marks.first?.caption == "1")
  h.undo()
  #expect(h.marks.last?.caption == "2")
  h.redo()
  #expect(h.marks.count == 1)
  h.undo()
  h.change { $0[0].pigment = .green }
  #expect(!h.canRedo)
  h.undo()
  #expect(h.marks.first?.pigment == .red)
}

@Test func maskEdgeToleranceDoesNotRevealCoveredCaptions() {
  let size = CGSize(width: 128, height: 128)
  let mask = Mark(ink: .redact, points: [.init(x: 19.0 / 128, y: 0), .init(x: 0.875, y: 0.5)])
  let hidden = Mark(ink: .label, points: [.init(x: 20.0 / 128, y: 0.125)], caption: "Hidden")
  var history = MarkHistory()
  history.change { $0 = [mask, hidden] }
  #expect(history.captionCovered(hidden, size: size))
  #expect(
    !history.captionCovered(hidden.shifted(CGSize(width: 0, height: 70), size: size), size: size))
  for x in [15, 17, 18, 20] {
    #expect(history.selection(at: CGPoint(x: x, y: 20), size: size, tolerance: 5) == 0)
  }
  // Even an exposed part of a caption would open its masked characters in the inspector.
  history.change { $0[0].points[0].x = 0.375 }
  #expect(history.selection(at: CGPoint(x: 23, y: 20), size: size, tolerance: 5) == nil)
  history.change { $0.removeFirst() }
  #expect(history.selection(at: CGPoint(x: 23, y: 20), size: size, tolerance: 5) == 0)
  history.undo()
  #expect(history.selection(at: CGPoint(x: 23, y: 20), size: size, tolerance: 5) == nil)
}

@Test func maskToleranceYieldsToAdjacentVisibleTargets() {
  let size = CGSize(width: 128, height: 128)
  let mask = Mark(ink: .redact, points: [.init(x: 19.0 / 128, y: 0), .init(x: 0.875, y: 0.5)])
  let hidden = Mark(ink: .label, points: [.init(x: 20.0 / 128, y: 0.125)], caption: "Hidden")
  let label = Mark(ink: .label, points: [.init(x: 14.0 / 128, y: 0.125)], caption: "I")
  let line = Mark(ink: .line, points: [.init(x: 0.125, y: 0), .init(x: 0.125, y: 0.5)])
  var history = MarkHistory()
  for neighbor in [label, line] {
    for order in [[neighbor, mask, hidden], [mask, hidden, neighbor]] {
      history.change { $0 = order }
      let outside = history.selection(at: CGPoint(x: 16, y: 20), size: size, tolerance: 5)
      let inside = history.selection(at: CGPoint(x: 18, y: 20), size: size, tolerance: 5)
      #expect(outside == order.firstIndex(of: neighbor))
      #expect(inside == order.firstIndex(of: mask))
    }
  }
}

@Test func fastEditorDragIncludesMouseUpAndBoundsTheStroke() {
  let size = CGSize(width: 500, height: 300)
  let start = Mark.unitPoint(CGPoint(x: 50, y: 60), in: size)
  var arrow = Mark(ink: .arrow, points: [start])
  arrow.extendStroke(to: CGPoint(x: 650, y: 240), in: size)
  #expect(arrow.points == [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 1, y: 0.8)])
  arrow.extendStroke(to: CGPoint(x: 50, y: 60), in: size)
  #expect(arrow.points == [start])
  var pen = Mark(ink: .pen, points: [start])
  for x in [100, 150, 150] { pen.extendStroke(to: CGPoint(x: x, y: 90), in: size) }
  #expect(pen.points.count == 3)
}
