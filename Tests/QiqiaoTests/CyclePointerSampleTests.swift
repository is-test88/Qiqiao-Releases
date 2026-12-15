import CoreGraphics
import Foundation
import Testing
@testable import Qiqiao

private let mainArea = CGRect(x: 0, y: 25, width: 1000, height: 700)
private let targetFrame = CGRect(x: 200, y: 150, width: 480, height: 320)

private func layer(
  _ level: Int = 0, pid: pid_t = 42, number: CGWindowID = 102, frame: CGRect = targetFrame,
  alpha: Double = 1
) -> [String: Any] {
  [kCGWindowLayer as String: level, kCGWindowOwnerPID as String: pid,
   kCGWindowNumber as String: number, kCGWindowBounds as String: frame.dictionaryRepresentation,
   kCGWindowAlpha as String: alpha]
}

private func resolvePointer(_ rows: [[String: Any]], focus: CGRect? = nil) -> CyclePointerSample? {
  CyclePointerSample.resolve(
    rows: rows, pid: 42, focused: focus, displays: [mainArea], pointer: CGPoint(x: 50, y: 100),
    mode: .always)
}

@Test func cyclePointerRequiresTopOwnerAndExactWindowWhenFocused() throws {
  let row = layer()
  let app = try #require(resolvePointer([row]))
  #expect(app.destination == CGPoint(x: 440, y: 310))
  #expect(app == resolvePointer([row], focus: targetFrame))
  #expect(app != resolvePointer([layer(number: 103)]))
  #expect(resolvePointer([row], focus: targetFrame.offsetBy(dx: 2, dy: 0)) == nil)
  #expect(resolvePointer([layer(pid: 41), row]) == nil)
  #expect(resolvePointer([layer(number: 0)]) == nil)
  #expect(resolvePointer([[:], row]) == nil)
  #expect(resolvePointer([]) == nil)
}

@Test func cyclePointerNeverLandsOnVisibleOverlay() {
  #expect(resolvePointer([layer(8), layer()]) == nil)
  #expect(resolvePointer([layer(8, alpha: 0), layer()]) != nil)
  #expect(resolvePointer([layer(8, frame: CGRect(x: -450, y: 60, width: 200, height: 300)), layer()]) == nil)
  #expect(resolvePointer([layer(8, pid: 55, frame: CGRect(x: 0, y: 0, width: 200, height: 25)), layer()]) != nil)
  #expect(resolvePointer([layer(alpha: 0)]) == nil)
  #expect(resolvePointer([layer(-1)]) == nil)
}
