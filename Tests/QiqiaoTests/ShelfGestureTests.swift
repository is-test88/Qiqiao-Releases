import Foundation
import Testing

@testable import Qiqiao

extension ShelfGesture {
  fileprivate mutating func at(
    _ x: CGFloat, _ t: TimeInterval, y: CGFloat = 0, shift: Bool = false,
    level: Int = 1, allowShift: Bool = true, allowShake: Bool = true
  ) -> Trigger? {
    sample(
      point: CGPoint(x: x, y: y), time: t, shiftOnly: shift, sensitivity: level,
      allowShift: allowShift, allowShake: allowShake)
  }
}

@Test func shiftRequiresAContinuousHoldAndFiresOnlyOnce() {
  var g = ShelfGesture()
  for t in [0.0, 0.09] { #expect(g.at(0, t, shift: true) == nil) }
  #expect(g.at(0, 0.1) == nil)
  #expect(g.at(0, 0.11, shift: true) == nil)
  #expect(g.at(0, 0.19, shift: true) == nil)
  #expect(g.at(0, 0.20, shift: true, allowShift: false) == nil)
  #expect(g.at(0, 0.21, shift: true) == nil)
  #expect(g.at(0, 0.50, shift: true) == nil)
  #expect(g.at(0, 0.61, shift: true) == nil)
  #expect(g.at(0, 0.62, shift: true) == .shift)
  #expect(g.at(0, 1, shift: true) == nil)
  #expect(g.at(0, 1.15, shift: true) == nil)
  for i in 0..<6 { #expect(g.at(i.isMultiple(of: 2) ? 0 : 80, 2 + Double(i) * 0.08) == nil) }
}

@Test func shakeRecognizesAccumulatedHorizontalVerticalAndDiagonalReversals() {
  for (x, y): (CGFloat, CGFloat) in [(4, 0), (0, -4), (-3, 3), (3, 3)] {
    var g = ShelfGesture()
    var hits: [ShelfGesture.Trigger] = []
    for i in 0...64 {
      let step = CGFloat(abs(i % 16 - 8))
      if let hit = g.at(-850 + x * step, Double(i) / 100, y: 10 + y * step) { hits.append(hit) }
    }
    #expect(hits == [.shake])
    #expect(g.at(10, 1, shift: true) == nil)
    #expect(g.at(10, 1.15, shift: true) == nil)
  }
}

@Test func shakeSensitivitySeparatesThreeDistances() {
  for (level, cutoff): (Int, CGFloat) in [(0, 46), (1, 24), (2, 14)] {
    for distance in [cutoff - 1, cutoff] {
      var g = ShelfGesture()
      #expect(g.at(0, 0, level: level) == nil)
      #expect(g.at(distance, 0.1, level: level) == nil)
      #expect(g.at(0, 0.2, level: level) == nil)
      let trigger = g.at(distance, 0.3, level: level)
      #expect(trigger == (distance == cutoff ? .shake : nil))
    }
  }
}

@Test func shakeRejectsCornersJitterAndSlowOrInterruptedDrags() {
  let traces: [[(CGFloat, CGFloat)]] = [
    [(0, 0), (50, 0), (50, 50), (0, 50), (0, 0)],
    [(0, 0), (100, 0), (90, 2), (101, -2), (93, 2), (112, 0)],
    [(0, 0), (55, 0), (5, 0), (4, 0), (6, 0)],
    [(0, 0), (550, 0), (0, 0), (550, 0)],
    [(0, 0), (20, 20), (40, 40), (60, 60), (80, 80)],
  ]
  for trace in traces {
    var g = ShelfGesture()
    for (i, p) in trace.enumerated() {
      #expect(g.at(p.0, Double(i) * 0.06, y: p.1) == nil)
    }
  }
  for speed in [0.005, 0.1] {
    var g = ShelfGesture()
    for (i, x) in [0, 11, 24, 35, 22, 12, 0, 15, 20, 39].enumerated() {
      #expect(g.at(CGFloat(x), Double(i) * speed) == nil)
    }
  }
  for t in [0.05, 0.5, .infinity, .nan] {
    var g = ShelfGesture()
    #expect(g.at(0, 0) == nil)
    #expect(g.at(70, 0.08) == nil)
    #expect(g.at(0, 0.16) == nil)
    #expect(g.at(70, t) == nil)
  }
}

@Test func stationarySamplesAndPreferenceChangesInvalidateOldStrokes() {
  var g = ShelfGesture()
  for (i, x) in [0, 60, 0, 0, 0, 0, 60].enumerated() {
    #expect(g.at(CGFloat(x), Double(i) * 0.08) == nil)
  }
  #expect(g.at(0, 0.53, allowShake: false) == nil)
  #expect(g.at(60, 0.6) == nil)
  #expect(g.at(0, 0.65) == nil)
  #expect(g.at(60, 0.7) == nil)
  #expect(g.at(0, 0.75, level: 2) == nil)
  #expect(g.at(.nan, 0.8) == nil)
  #expect(g.at(0, 0.85) == nil)
}

@Test func minimumDurationAndThirtyHertzSampling() {
  for interval in [0.024, 0.026, 1.0 / 30] {
    var g = ShelfGesture()
    #expect(g.at(0, 0) == nil)
    #expect(g.at(52, interval) == nil)
    #expect(g.at(1, interval * 2) == nil)
    let result = g.at(54, interval * 3)
    #expect(result == (interval * 3 >= 0.075 ? .shake : nil))
  }
  var g = ShelfGesture()
  for i in 0...15 {
    let result = g.at(0, Double(i) / 30, shift: true, allowShake: false)
    #expect(result == (i == 4 ? .shift : nil))
  }
}

@Test func shakeCanBeginAfterDraggingAcrossTheScreen() {
  var g = ShelfGesture()
  for i in 0...10 {
    #expect(g.at(CGFloat(i * 38), Double(i) * 0.058) == nil)
  }
  #expect(g.at(354, 0.67, y: 3) == nil)
  #expect(g.at(381, 0.76, y: -2) == nil)
  #expect(g.at(353, 0.85, y: 1) == .shake)
}
