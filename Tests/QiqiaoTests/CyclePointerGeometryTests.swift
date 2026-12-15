import CoreGraphics
import Testing

@testable import Qiqiao

private let pointerMain = CGRect(x: 0, y: 24, width: 1000, height: 700)
private let pointerLeft = CGRect(x: -800, y: -100, width: 800, height: 600)

@Test func pointerGeometryClipsToVisibleWindowOnLargestDisplayIntersection() {
  let window = CGRect(x: -480, y: -200, width: 600, height: 700)
  let screens = [pointerMain, pointerLeft]
  let origin = CGPoint(x: 20, y: 50)
  let center = CGPoint(x: -240, y: 200)
  for mode in [CyclePointerMode.always, .acrossDisplays] {
    #expect(CyclePointerGeometry.destination(
      window: window, displays: screens, pointer: origin, mode: mode) == center)
  }
  #expect(CyclePointerGeometry.destination(
    window: window, displays: screens, pointer: origin, mode: .off) == nil)
  // On the same screen but outside the window.
  let same = CGPoint(x: -700, y: 0)
  #expect(CyclePointerGeometry.destination(
    window: window, displays: screens, pointer: same, mode: .acrossDisplays) == nil)
  #expect(CyclePointerGeometry.destination(
    window: window, displays: screens, pointer: same, mode: .always) == center)
}

@Test func pointerGeometryNeverCountsMirroredAreasTwiceAndResolvesTiesStably() {
  let screens = [pointerLeft, pointerLeft, pointerMain]
  let left = CGPoint(x: -500, y: 100)
  let right = CGPoint(x: 0, y: 100)
  let widerRight = CGRect(x: -100, y: 100, width: 250, height: 100)
  #expect(CyclePointerGeometry.destination(
    window: widerRight, displays: screens, pointer: left, mode: .acrossDisplays)
    == CGPoint(x: 75, y: 150))
  let tie = CGRect(x: -100, y: 100, width: 200, height: 100)
  for point in [left, right] {
    #expect(CyclePointerGeometry.destination(
      window: tie, displays: screens, pointer: point, mode: .acrossDisplays) == nil)
  }
  #expect(CyclePointerGeometry.destination(
    window: tie, displays: screens, pointer: right, mode: .always) == CGPoint(x: 50, y: 150))
  #expect(CyclePointerGeometry.destination(
    window: tie, displays: screens, pointer: .zero, mode: .always) == CGPoint(x: -50, y: 150))
}

@Test func pointerGeometryUsesUsableFramesAndPreservesFractionalCenters() {
  let window = CGRect(x: 999, y: 23, width: 2, height: 2)
  let screens = [pointerMain, pointerLeft]
  let bar = CGPoint(x: 10, y: 5)
  #expect(CyclePointerGeometry.destination(
    window: window, displays: screens, pointer: bar, mode: .acrossDisplays) == nil)
  #expect(CyclePointerGeometry.destination(
    window: window, displays: screens, pointer: bar, mode: .always) == CGPoint(x: 999.5, y: 24.5))
  for y in [0, 724] {
    let excluded = CGRect(x: 10, y: CGFloat(y), width: 100, height: 24)
    #expect(CyclePointerGeometry.destination(
      window: excluded, displays: screens, pointer: bar, mode: .always) == nil)
  }
}

@Test func pointerGeometryRejectsInvalidWindowsAndIgnoresMalformedDisplays() {
  let valid = CGRect(x: 10, y: 40, width: 40, height: 20)
  let point = CGPoint(x: -100, y: 50)
  let invalid: [CGRect] = [
    .null, .zero, .infinite, CGRect(x: 40, y: 40, width: -30, height: 10),
    CGRect(x: CGFloat.nan, y: 50, width: 30, height: 10),
    CGRect(x: 40, y: 40, width: CGFloat.infinity, height: 10),
    CGRect(x: CGFloat.greatestFiniteMagnitude, y: 40, width: CGFloat.greatestFiniteMagnitude, height: 5),
  ]
  for frame in invalid {
    #expect(CyclePointerGeometry.destination(
      window: frame, displays: [pointerMain], pointer: point, mode: .always) == nil)
  }
  #expect(CyclePointerGeometry.destination(
    window: valid, displays: [], pointer: point, mode: .always) == nil)
  #expect(CyclePointerGeometry.destination(
    window: valid, displays: invalid + [pointerLeft, pointerMain], pointer: point,
    mode: .acrossDisplays) == CGPoint(x: 30, y: 50))
  for value in [CGFloat.nan, .infinity, -.infinity] {
    #expect(CyclePointerGeometry.destination(
      window: valid, displays: [pointerMain], pointer: CGPoint(x: 8, y: value), mode: .always) == nil)
  }
}
