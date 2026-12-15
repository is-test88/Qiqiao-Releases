import Foundation
import Testing

@testable import Qiqiao

private struct HoverFixture {
  let screen = CGRect(x: -1600, y: -1200, width: 1200, height: 800)
  let left = CGRect(x: -1600, y: -424, width: 510, height: 24)
  let right = CGRect(x: -910, y: -424, width: 510, height: 24)

  func layout(width: CGFloat = 1328) -> BarLayout {
    BarLayout(
      divider: CGRect(x: -540 - width, y: -432, width: width, height: 32),
      anchor: CGRect(x: -500, y: -432, width: 24, height: 32), screen: screen)
  }

  func eligible(
    _ x: CGFloat, _ y: CGFloat = -416, notched: Bool = true, width: CGFloat = 1328,
    setting: DividerHover = .normal, pressed: Bool = false, modified: Bool = false,
    menu: Bool = false
  ) -> Bool {
    setting.eligible(
      layout: layout(width: width), left: notched ? left : nil, right: notched ? right : nil,
      pointer: CGPoint(x: x, y: y), pressed: pressed, modified: modified, menu: menu)
  }
}

@Test func dividerHoverDelaysAndInterruptions() {
  let f = HoverFixture()
  #expect(DividerHover.allCases.map(\.rawValue) == [0, 300, 600, 1000, 1500])
  #expect(DividerHover.allCases.map(\.title) == ["关闭", "0.3 秒", "0.6 秒", "1 秒", "1.5 秒"])
  for setting in DividerHover.allCases {
    #expect(f.eligible(-700, setting: setting) == (setting != .off))
    #expect(!f.eligible(-700, setting: setting, pressed: true))
    #expect(!f.eligible(-700, setting: setting, modified: true))
    #expect(!f.eligible(-700, setting: setting, menu: true))
  }
}

@Test func dividerHoverExcludesRestoreAndOtherScreens() {
  let f = HoverFixture()
  #expect(f.eligible(-1600, -400))
  #expect(!f.eligible(-1600.5))
  #expect(f.eligible(-564.5, -432))
  #expect(!f.eligible(-564))
  #expect(!f.eligible(-540))
  #expect(!f.eligible(-490))
  #expect(!f.eligible(-700, -432.5))
  #expect(!f.eligible(-700, -399.5))
  #expect(!f.eligible(-700, width: 1199.5))
  #expect(f.eligible(-700, width: 1200))
  #expect(!f.eligible(-560, width: 24))
}

@Test func dividerHoverRespectsBothSafeStrips() {
  let f = HoverFixture()
  #expect(f.eligible(-1090.5))
  #expect(!f.eligible(-1090))
  #expect(!f.eligible(-910.5))
  #expect(f.eligible(-910))
  #expect(!f.eligible(-1000, -430))
  #expect(f.eligible(-1000, -430, notched: false))
}

@Test func dividerHoverRejectsInvalidGeometry() {
  let f = HoverFixture()
  for value in [CGFloat.nan, .infinity, -.infinity] {
    #expect(!f.eligible(value))
    #expect(!f.eligible(-700, value))
    #expect(!f.eligible(-700, width: value))
  }
  func valid(_ left: CGRect?, _ right: CGRect?) -> Bool {
    DividerHover.normal.eligible(
      layout: f.layout(), left: left, right: right, pointer: CGPoint(x: -700, y: -420),
      pressed: false, modified: false, menu: false)
  }
  #expect(!valid(nil, f.right))
  #expect(!valid(f.left, nil))
  #expect(!valid(f.left, f.right.offsetBy(dx: 0, dy: -1)))
  #expect(!valid(f.left, f.right.offsetBy(dx: -380, dy: 0)))
}
