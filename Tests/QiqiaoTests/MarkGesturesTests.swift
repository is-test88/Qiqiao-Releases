import Foundation
import Testing

@testable import Qiqiao

@Test func constrainedShapesUseImagePixelsInEveryQuadrant() throws {
  let size = CGSize(width: 1024, height: 256)
  let center = CGPoint(x: 512, y: 128)
  for ink in [Ink.box, .ellipse, .arrow, .line] {
    for x: CGFloat in [-1, 1] {
      for y: CGFloat in [-1, 1] {
        let origin = Mark(ink: ink, points: [CGPoint(x: 0.5, y: 0.5)])
        var gesture = MarkStroke(origin, at: center, pixelsPerPoint: 1)
        let target = CGPoint(x: center.x + x * 182, y: center.y + y * 35)
        gesture.update(target, size: size, constrained: false)
        let free = gesture.live
        gesture.update(target, size: size, constrained: true)
        let end = try #require(gesture.live.handles(in: size).dropFirst().first)
        if ink == .box || ink == .ellipse {
          #expect(end == CGPoint(x: center.x + x * 128, y: center.y + y * 128))
        } else {
          #expect(end == CGPoint(x: target.x, y: center.y))
        }
        gesture.update(target, size: size, constrained: false)
        #expect(gesture.live == free)
        let resized = free.adjusted(CGSize(width: -x * 124, height: y * 60),
                                    size: size, handle: 1, constrained: true)
        #expect(resized.handles(in: size)[0] == center)
        let tip = resized.handles(in: size)[1]
        #expect(tip.y == center.y + y * 95)
        #expect(tip.x == (ink == .box || ink == .ellipse ? center.x + x * 95 : center.x))
      }
    }
  }
}

@Test func reframingRetainsOffCanvasPointsAndMaskCoverageThroughHistory() throws {
  let original = CGRect(x: 34, y: 51, width: 513, height: 311)
  let small = CGRect(x: 205, y: 177, width: 88, height: 70)
  let mask = Mark(ink: .mosaic, points: [CGPoint(x: 38 / 513.0, y: 20 / 311.0),
                                        CGPoint(x: 80 / 513.0, y: 93 / 311.0)])
  let arrow = Mark(ink: .arrow, points: [CGPoint(x: 0.1, y: 0.3), CGPoint(x: 0.4, y: 0.6)])
  var h = MarkHistory()
  h.change { $0 = [mask, arrow] }
  h.reframe(from: original, to: small)
  #expect(h.hasCropHistory && h.crop == small)
  #expect(h.marks[0].coverage(in: small.size).maxX < 0)
  #expect(h.marks[1].thickness(small.size) == arrow.thickness(original.size))
  h.change { $0[1].pigment = .blue }
  h.reframe(from: small, to: original)
  #expect(h.crop == nil && h.frameRect == original)
  #expect(h.marks[0].coverage(in: original.size) == mask.coverage(in: original.size))
  #expect(h.marks[1].pigment == .blue)
  h.undo()
  #expect(h.crop == small && h.marks[1].pigment == .blue)
  h.undo()
  #expect(h.crop == small && h.marks[1].pigment == .red)
  h.undo()
  #expect(h.crop == nil && h.marks == [mask, arrow] && h.hasCropHistory)
  h.redo()
  #expect(h.crop == small)
  h.undo()
  h.change { $0.removeLast() }
  #expect(!h.canRedo && !h.hasCropHistory)
}

@Test func polylineTargetsAllSegmentsAndNodesButNeverClosesThePath() throws {
  let size = CGSize(width: 300, height: 200)
  let line = Mark(ink: .line, points: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.9, y: 0.1),
                                       CGPoint(x: 0.9, y: 0.9)])
  #expect(line.hit(CGPoint(x: 150, y: 20), size: size, tolerance: 1))
  #expect(line.hit(CGPoint(x: 270, y: 100), size: size, tolerance: 1))
  #expect(!line.hit(CGPoint(x: 150, y: 100), size: size, tolerance: 1))
  #expect(line.handle(at: CGPoint(x: 270, y: 20), size: size, radius: 3) == 1)
  let changed = line.adjusted(CGSize(width: -60, height: 15), size: size, handle: 1, constrained: true)
  #expect(changed.points == [line.points[0], CGPoint(x: 0.7, y: 0.1), line.points[2]])
  #expect(changed.adjusted(CGSize(width: -40, height: 15), size: size, handle: nil, constrained: true)
    .handles(in: size) == [CGPoint(x: 0, y: 20), CGPoint(x: 180, y: 20), CGPoint(x: 240, y: 180)])
}

@Test func badgeSelectionRespectsSafetyAndVisualStacking() {
  let size = CGSize(width: 100, height: 100)
  let point = CGPoint(x: 50, y: 50)
  let badge = Mark(ink: .number, points: [CGPoint(x: 0.5, y: 0.5)])
  let ends = [CGPoint(x: 0.3, y: 0.3), CGPoint(x: 0.7, y: 0.7)]
  var h = MarkHistory()
  h.change { $0 = [badge, Mark(ink: .highlight, points: ends)] }
  #expect(h.selection(at: point, size: size, tolerance: 1) == 0)
  h.change { $0.append(Mark(ink: .mosaic, points: ends)) }
  h.change { $0.append(badge) }
  #expect(h.selection(at: point, size: size, tolerance: 1) == 2)
  h.change { $0.remove(at: 2) }
  #expect(h.selection(at: point, size: size, tolerance: 1) == 2)
  #expect(h.marks[2].caption == "2")
}

@Test func widthWheelAccumulatesTrackpadMotionButHonorsBoundsAndMomentum() throws {
  var wheel = MarkWidthWheel()
  let style = MarkStyle(pigment: .blue, weight: 1, percent: 75)
  let starting = wheel.adjust(style, delta: 10, precise: true)
  let reversed = wheel.adjust(style, delta: -8, precise: true)
  let momentum = wheel.adjust(style, delta: -12, precise: true, momentum: true)
  #expect(starting == nil && reversed == nil && momentum == nil)
  let stepDown = wheel.adjust(style, delta: -4, precise: true)
  let thin = try #require(stepDown)
  #expect(thin == MarkStyle(pigment: .blue, weight: 0.7, percent: 75))
  let lowerLimit = wheel.adjust(thin, delta: -1, precise: false)
  let twoSteps = wheel.adjust(thin, delta: 90, precise: false)
  #expect(lowerLimit == nil && twoSteps == style)
  let stepUp = wheel.adjust(style, delta: 1, precise: false)
  let thick = try #require(stepUp)
  #expect(thick.weight == 1.7)
  let upperLimit = wheel.adjust(thick, delta: 20, precise: true)
  #expect(upperLimit == nil)
}
