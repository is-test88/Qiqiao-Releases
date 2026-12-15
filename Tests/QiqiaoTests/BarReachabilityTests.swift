import CoreGraphics
import Testing

@testable import Qiqiao

private let reachScreen = CGRect(x: -1600, y: -1000, width: 1440, height: 900)
private let reachLeft = CGRect(x: -1600, y: -128, width: 620, height: 28)
private let reachRight = CGRect(x: -680, y: -128, width: 520, height: 28)

private func reachLayout(
  end: CGFloat = -560, width: CGFloat = 3000, anchorX: CGFloat = -500
) -> BarLayout {
  BarLayout(
    divider: CGRect(x: end - width, y: -132, width: width, height: 32),
    anchor: CGRect(x: anchorX, y: -132, width: 24, height: 32),
    screen: reachScreen)
}

@Test func barReachabilityChecksBothVisibleTargetsAndNotchEdges() {
  for bar in [
    reachLayout(), reachLayout(end: reachRight.minX + 20, width: 20),
    reachLayout(end: reachLeft.maxX, anchorX: reachRight.minX),
    reachLayout(end: -1050, anchorX: reachLeft.maxX - 24),
    reachLayout(end: -230, anchorX: reachScreen.maxX - 24),
  ] {
    #expect(bar.reachable(left: reachLeft, right: reachRight))
  }
  for bar in [
    reachLayout(end: reachRight.minX + 19.5),
    reachLayout(end: reachLeft.maxX + 0.5),
    reachLayout(end: -800),
    reachLayout(end: -1100, anchorX: reachLeft.maxX - 23.5),
    reachLayout(end: -1100, anchorX: reachRight.minX - 0.5),
  ] {
    #expect(bar.reachable(left: nil, right: nil))
    #expect(!bar.reachable(left: reachLeft, right: reachRight))
  }
}

@Test func barReachabilityRejectsClippedOrMisplacedControlsWithoutNotch() {
  let good = reachLayout()
  let clipped = BarLayout(
    divider: good.divider.offsetBy(dx: 0, dy: 0.5), anchor: good.anchor, screen: good.screen)
  #expect(clipped.safe)
  #expect(!clipped.reachable(left: nil, right: nil))
  for bar in [
    BarLayout(
      divider: CGRect(x: -580, y: -118, width: 20, height: 4), anchor: good.anchor,
      screen: good.screen),
    reachLayout(width: 19.5), reachLayout(end: reachScreen.minX + 26),
    reachLayout(end: -490), reachLayout(anchorX: reachScreen.maxX - 23.5),
    BarLayout(
      divider: good.divider.offsetBy(dx: 0, dy: -100),
      anchor: good.anchor.offsetBy(dx: 0, dy: -100), screen: good.screen),
  ] {
    #expect(!bar.reachable(left: nil, right: nil))
  }
}

@Test func barReachabilityRejectsPartialOrInconsistentAuxiliaryAreas() {
  let bar = reachLayout()
  let pairs: [(CGRect?, CGRect?)] = [
    (nil, reachRight), (reachLeft, nil), (.zero, .zero),
    (reachRight, reachLeft), (.null, reachRight), (reachLeft, .infinite),
    (reachLeft, reachRight.offsetBy(dx: -300, dy: 0)),
    (reachLeft, reachRight.offsetBy(dx: -301, dy: 0)),
    (reachLeft.offsetBy(dx: -1, dy: 0), reachRight),
    (reachLeft.offsetBy(dx: 0, dy: -1), reachRight.offsetBy(dx: 0, dy: -1)),
    (reachLeft.insetBy(dx: 0, dy: 1).offsetBy(dx: 0, dy: 1), reachRight),
    (reachLeft, CGRect(x: -490, y: -128, width: 330, height: 28)),
  ]
  for (left, right) in pairs {
    #expect(!bar.reachable(left: left, right: right))
  }
}

@Test func barReachabilityUsesOnlyTheCurrentDisplay() {
  let bar = reachLayout()
  let dx: CGFloat = 2000
  let dy: CGFloat = 1400
  func shifted(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: dx, dy: dy) }
  let other = BarLayout(
    divider: shifted(bar.divider), anchor: shifted(bar.anchor), screen: shifted(bar.screen))
  #expect(other.reachable(left: shifted(reachLeft), right: shifted(reachRight)))
  #expect(!other.reachable(left: reachLeft, right: reachRight))
  #expect(!bar.reachable(left: shifted(reachLeft), right: shifted(reachRight)))
}

@Test func barReachabilityRejectsMalformedAndNonfiniteGeometry() {
  let bar = reachLayout()
  for rect in [
    CGRect.zero, .null, .infinite, CGRect(x: CGFloat.nan, y: -132, width: 24, height: 32),
    CGRect(x: -500, y: -132, width: CGFloat.infinity, height: 32),
    CGRect(x: -500, y: -132, width: -24, height: 32),
    CGRect(x: -500, y: -100, width: 24, height: -32),
    CGRect(
      x: CGFloat.greatestFiniteMagnitude, y: 0, width: CGFloat.greatestFiniteMagnitude, height: 32),
  ] {
    for sample in [
      BarLayout(divider: rect, anchor: bar.anchor, screen: bar.screen),
      BarLayout(divider: bar.divider, anchor: rect, screen: bar.screen),
      BarLayout(divider: bar.divider, anchor: bar.anchor, screen: rect),
    ] {
      #expect(!sample.reachable(left: nil, right: nil))
    }
    #expect(!bar.reachable(left: rect, right: reachRight))
  }
}

private func raised(_ row: BarLayout, by rise: CGFloat) -> (CGRect, CGRect) {
  (row.anchor.offsetBy(dx: 0, dy: rise), row.divider.offsetBy(dx: 0, dy: rise))
}

private func offDisplay(
  _ row: BarLayout, anchor: CGRect, divider: CGRect,
  anchorVisible: Bool, dividerVisible: Bool, screen: CGRect?
) -> Bool {
  row.takenOffDisplay(
    anchor: anchor, divider: divider, anchorVisible: anchorVisible,
    dividerVisible: dividerVisible, screen: screen)
}

@Test func barVerifiedRowOnItsDisplayIsNotOffDisplay() {
  let row = reachLayout()
  #expect(row.reachable(left: nil, right: nil))
  for visible in [true, false] {
    // Both controls are on the display: judge the geometry as usual.
    #expect(!offDisplay(
      row, anchor: row.anchor, divider: row.divider, anchorVisible: true, dividerVisible: visible,
      screen: row.screen))
    #expect(!offDisplay(
      row, anchor: row.anchor, divider: row.divider, anchorVisible: visible, dividerVisible: true,
      screen: row.screen))
  }
}

@Test func barSharedRiseDoesNotMaskLostControlOrChangedDisplay() {
  let row = reachLayout()
  let (anchor, divider) = raised(row, by: 12)
  for visible in [true, false] {
    for screen in [nil, row.screen] as [CGRect?] {
      #expect(!offDisplay(
        row, anchor: anchor, divider: divider, anchorVisible: visible,
        dividerVisible: !visible, screen: screen))
    }
    for screen in [row.screen.offsetBy(dx: 0, dy: 12), row.screen.insetBy(dx: 20, dy: 0)] {
      #expect(!offDisplay(
        row, anchor: anchor, divider: divider, anchorVisible: visible,
        dividerVisible: visible, screen: screen))
    }
  }
}

@Test func barRowRaisedAsAWholeIsOffDisplay() {
  let row = reachLayout()
  for rise in [CGFloat(1), 12, 24, 37, 128, 256] {
    let (anchor, divider) = raised(row, by: rise)
    // Still straddling the top edge reports the display; entirely off reports none.
    for screen in [nil, row.screen] as [CGRect?] {
      for visible in [true, false] {
        #expect(offDisplay(
          row, anchor: anchor, divider: divider, anchorVisible: visible, dividerVisible: visible,
          screen: screen))
      }
    }
    // The strict check keeps rejecting it, so nothing may be clicked for now.
    #expect(!BarLayout(divider: divider, anchor: anchor, screen: row.screen).reachable(
      left: nil, right: nil))
  }
}

@Test func barRowLoweredMovedApartOrResizedIsStillAFailure() {
  let row = reachLayout()
  let samples: [(CGRect, CGRect)] = [
    raised(row, by: -1),  // Drifting down off the menu row.
    (row.anchor.offsetBy(dx: 40, dy: 0), row.divider.offsetBy(dx: 40, dy: 0)),
    (row.anchor.offsetBy(dx: 0, dy: 24), row.divider.offsetBy(dx: 0, dy: 12)),
    (row.anchor, CGRect(x: row.divider.minX, y: row.divider.minY, width: 24, height: 32)),
    raised(row, by: 257),
    (.zero, row.divider),
  ]
  for (anchor, divider) in samples {
    for screen in [nil, row.screen] as [CGRect?] {
      for visible in [true, false] {
        #expect(!offDisplay(
          row, anchor: anchor, divider: divider, anchorVisible: visible, dividerVisible: visible,
          screen: screen))
      }
    }
  }
}

@Test func barRowKeepsItsPlaceWhenOrderedOutOrLeftWithoutADisplay() {
  let row = reachLayout()
  // The system ordered the windows out where they were.
  #expect(offDisplay(
    row, anchor: row.anchor, divider: row.divider, anchorVisible: false, dividerVisible: false,
    screen: row.screen))
  #expect(offDisplay(
    row, anchor: row.anchor, divider: row.divider, anchorVisible: false, dividerVisible: false,
    screen: nil))
  // The display has not come back after sleep: same frames, no screen under them.
  #expect(offDisplay(
    row, anchor: row.anchor, divider: row.divider, anchorVisible: true, dividerVisible: true,
    screen: nil))
  // Another display frame under unchanged frames is a rearrangement, not a pause.
  let rearranged = row.screen.offsetBy(dx: 0, dy: -40)
  #expect(!offDisplay(
    row, anchor: row.anchor, divider: row.divider, anchorVisible: true, dividerVisible: true,
    screen: rearranged))
}

@Test func barOffDisplayIsRelativeToTheRowVerifiedOnThatDisplay() {
  // A 24-point row at the right end of a display placed left of the main one.
  let lower = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
  let row = BarLayout(
    divider: CGRect(x: -52, y: 856, width: 24, height: 24),
    anchor: CGRect(x: -28, y: 856, width: 24, height: 24), screen: lower)
  #expect(row.reachable(left: nil, right: nil))
  let (anchor, divider) = raised(row, by: 30)
  #expect(offDisplay(row, anchor: anchor, divider: divider, anchorVisible: true, dividerVisible: true, screen: nil))
  #expect(!offDisplay(row, anchor: row.anchor, divider: row.divider, anchorVisible: true, dividerVisible: true, screen: lower))
  // The same x range at the top of a display stacked above belongs to another row.
  let upper = BarLayout(
    divider: CGRect(x: -52, y: 1936, width: 24, height: 24),
    anchor: CGRect(x: -28, y: 1936, width: 24, height: 24),
    screen: CGRect(x: -1920, y: 880, width: 1920, height: 1080))
  #expect(upper.reachable(left: nil, right: nil))
  #expect(!offDisplay(upper, anchor: row.anchor, divider: row.divider, anchorVisible: true, dividerVisible: true, screen: nil))
  #expect(!offDisplay(row, anchor: upper.anchor, divider: upper.divider, anchorVisible: true, dividerVisible: true, screen: nil))
}
