import AppKit
import Testing

@testable import Qiqiao

@Test func barPlacementAcceptsHostedIconSlotsThatStartAboveTheDisplay() {
  let display = ShotDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                            quartz: CGRect(x: 0, y: 0, width: 1920, height: 1080), scale: 2)
  // The window of a hosted icon is a slot taller than the bar. On macOS 27 it
  // starts one point above the display, which is still in the menu bar.
  #expect(!display.quartz.contains(CGRect(x: 1378, y: -1, width: 38, height: 33)))
  #expect(BarPlacement.hosted(CGRect(x: 1378, y: -1, width: 38, height: 33), on: display))
  #expect(BarPlacement.hosted(CGRect(x: 1378, y: 0, width: 24, height: 24), on: display))
  #expect(!BarPlacement.hosted(CGRect(x: 1378, y: 20, width: 38, height: 33), on: display))
  #expect(!BarPlacement.hosted(CGRect(x: 1910, y: 0, width: 38, height: 33), on: display))
  #expect(!BarPlacement.hosted(CGRect(x: 1918, y: 0, width: 2, height: 33), on: display))
}
