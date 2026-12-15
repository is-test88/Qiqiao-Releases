import CoreGraphics
import Foundation
import Testing

@testable import Qiqiao

private let display = CGRect(x: -1500, y: -1000, width: 1440, height: 900)
private let leading = CGRect(x: -1500, y: -132, width: 620, height: 32)
private let trailing = CGRect(x: -680, y: -132, width: 620, height: 32)

@Test func shelfNotchUsesRealEdgesAndContinuousDwell() {
  var detector = ShelfNotch()
  func hit(_ x: CGFloat, _ y: CGFloat, _ time: Double) -> Bool {
    detector.sample(CGPoint(x: x, y: y), frame: display, left: leading, right: trailing, time: time)
  }
  #expect(!hit(-880, -100, 0))
  #expect(!hit(-780, -133, 0.179))
  #expect(hit(-680, -156, 0.18))
  #expect(!hit(-680, -156.1, 0.19))
  #expect(!hit(-780, -130, 0.20))
  #expect(!hit(-880.1, -130, 0.30))
  #expect(!hit(-679.9, -130, 0.31))
  #expect(!hit(-780, -99.9, 0.32))
  #expect(!hit(-780, -130, 0.33))
  #expect(!hit(-780, -130, 0.60))
  #expect(!hit(-780, -130, 0.55))
  #expect(!hit(-780, -130, .nan))
  #expect(!hit(-780, -130, 0.72))
}

@Test func shelfNotchRestartsOnScreenOrGeometryChange() {
  var detector = ShelfNotch()
  func hit(_ time: Double, dx: CGFloat, narrower: Bool = false) -> Bool {
    detector.sample(
      CGPoint(x: -780 + dx, y: -120), frame: display.offsetBy(dx: dx, dy: 0),
      left: leading.offsetBy(dx: dx, dy: 0),
      right: trailing.offsetBy(dx: dx - (narrower ? 1 : 0), dy: 0), time: time)
  }
  #expect(!hit(0, dx: 0))
  #expect(!hit(0.1, dx: 1500))
  #expect(!hit(0.2, dx: 1500))
  #expect(!hit(0.3, dx: 1500, narrower: true))
  #expect(!hit(0.4, dx: 1500, narrower: true))
  #expect(hit(0.5, dx: 1500, narrower: true))
}

@Test func shelfNotchRejectsAbsentAndInvalidAuxiliaryAreas() {
  let pairs: [(CGRect?, CGRect?)] = [
    (nil, nil), (.zero, .zero), (leading, nil), (nil, trailing),
    (.null, trailing), (leading, .infinite), (trailing, leading),
    (leading.offsetBy(dx: -1, dy: 0), trailing),
    (leading, trailing.offsetBy(dx: 0, dy: -1)),
    (leading, trailing.offsetBy(dx: -200, dy: 0)),
  ]
  for (left, right) in pairs {
    var detector = ShelfNotch()
    for time in [0.0, 0.1, 0.2] {
      let hit = detector.sample(
        CGPoint(x: -780, y: -120), frame: display, left: left, right: right, time: time)
      #expect(!hit)
    }
  }
}
