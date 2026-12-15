import Foundation
import Testing

@testable import Qiqiao

@Test func requireReachableMenuAnchor() {
  let screen = CGRect(x: -1600, y: 0, width: 1600, height: 900)
  let anchor = CGRect(x: -100, y: 875, width: 24, height: 25)
  #expect(
    BarLayout.safe(
      divider: CGRect(x: -1900, y: 875, width: 1780, height: 25), anchor: anchor, screen: screen))
  for rect in [
    CGRect.zero, CGRect(x: -74, y: 875, width: 24, height: 25),
    CGRect(x: -1200, y: 410, width: 24, height: 25),
    CGRect(x: -2200, y: 875, width: 100, height: 25),
  ] {
    #expect(!BarLayout.safe(divider: rect, anchor: anchor, screen: screen))
  }
  #expect(
    !BarLayout.safe(
      divider: CGRect(x: -120, y: 875, width: 20, height: 25),
      anchor: anchor.offsetBy(dx: 200, dy: 0), screen: screen))
}
