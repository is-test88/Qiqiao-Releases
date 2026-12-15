import Foundation
import Testing

@testable import Qiqiao

private let blankLayout = BarLayout(
  divider: CGRect(x: -1528, y: -232, width: 1328, height: 32),
  anchor: CGRect(x: -160, y: -232, width: 24, height: 32),
  screen: CGRect(x: -1200, y: -1000, width: 1200, height: 800))
private let blankLeft = CGRect(x: -1200, y: -224, width: 500, height: 24)
private let blankRight = CGRect(x: -500, y: -224, width: 500, height: 24)

@Test func dividerBlankHitAndHoverShareExactBoundaries() {
  let cases: [(CGFloat, CGFloat, Bool)] = [
    (-1200.5, -216, false), (-1200, -200, true), (-700.5, -232, true),
    (-700, -216, false), (-600, -231, false), (-500.5, -200, false),
    (-500, -200, true), (-224.5, -216, true), (-224, -216, false),
    (-201, -216, false), (-150, -216, false), (-340, -199.5, false),
    (-340, -232.5, false), (.nan, -216, false), (-340, .infinity, false),
  ]
  for (x, y, expected) in cases {
    let point = CGPoint(x: x, y: y)
    let hit = blankLayout.containsBlank(point, left: blankLeft, right: blankRight)
    #expect(hit == expected)
    let hover = DividerHover.normal.eligible(
      layout: blankLayout, left: blankLeft, right: blankRight, pointer: point,
      pressed: false, modified: false, menu: false)
    #expect(hover == hit)
  }
}

@Test func dividerBlankHitDoesNotDependOnHoverPreferenceOrButtonState() {
  let point = CGPoint(x: -600, y: -200)
  #expect(blankLayout.containsBlank(point, left: nil, right: nil))
  for delay in DividerHover.allCases {
    #expect(!delay.eligible(
      layout: blankLayout, left: nil, right: nil, pointer: point,
      pressed: true, modified: false, menu: false))
  }
  #expect(!DividerHover.off.eligible(
    layout: blankLayout, left: nil, right: nil, pointer: point,
    pressed: false, modified: false, menu: false))
}

@Test func dividerBlankHitRejectsUnreachableAndPartiallyExpandedLayouts() {
  let point = CGPoint(x: -340, y: -216)
  #expect(!blankLayout.containsBlank(point, left: blankLeft, right: nil))
  #expect(!blankLayout.containsBlank(point, left: nil, right: blankRight))
  #expect(!blankLayout.containsBlank(
    point, left: blankLeft, right: blankRight.offsetBy(dx: 0, dy: -1)))
  for divider in [
    CGRect(x: -1399, y: -232, width: 1199, height: 32),
    blankLayout.divider.offsetBy(dx: 100, dy: 0),
    blankLayout.divider.offsetBy(dx: -400, dy: 0),
    blankLayout.divider.offsetBy(dx: 0, dy: -8),
    .null, .infinite,
  ] {
    let layout = BarLayout(divider: divider, anchor: blankLayout.anchor, screen: blankLayout.screen)
    #expect(!layout.containsBlank(point, left: blankLeft, right: blankRight))
  }
}
