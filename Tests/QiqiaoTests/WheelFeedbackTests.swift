import CoreGraphics
import Testing

@testable import Qiqiao

@Test func smallWheelTicksRespondOnFirstFrameWithoutOvershoot() {
  for hz in [60, 120] {
    for feel in WheelFeel.allCases {
      for step in [1, 2, 3, 5, 17, 60, 91, 133, 300] {
        for sign in [-1, 1] {
          var motion = WheelMotion()
          motion.add(sign * step, at: 0)
          #expect(motion.take(at: 0, feel: feel) == 0)
          var total = 0
          for frame in 1...hz {
            let dy = motion.take(at: Double(frame) / Double(hz), feel: feel)
            if frame == 1 { #expect(dy * sign >= 1) }
            #expect(dy * sign >= 0)
            total += dy
            if motion.remaining == 0 { break }
          }
          #expect(total == sign * step)
        }
      }
    }
  }
}

@Test func changingPhysicalWheelAxisCancelsOnlyOldTail() {
  let target = WheelDestination(window: 1, foreground: 3)
  var buffer = WheelBuffer()
  buffer.add(x: 0, y: 90, target: target, at: 0)
  #expect(buffer.take(target: target, at: 0.02, feel: .standard).y > 0)
  buffer.add(x: -20, y: 0, target: target, at: 0.04)
  let lateral = buffer.take(target: target, at: 0.06, feel: .standard)
  #expect(lateral.x < 0 && lateral.y == 0)
  buffer.add(x: 0, y: 70, target: target, at: 0.07)
  let vertical = buffer.take(target: target, at: 0.1, feel: .standard)
  #expect(vertical.x == 0 && vertical.y > 0)
}

@MainActor @Test func wheelFeedbackReflectsRoutedAxisAndRule() throws {
  let wheel = Wheel(canPost: { false }, foreground: { .init(pid: 3, id: "test.app") })
  defer { wheel.stop() }
  func handle(_ flag: CGEventFlags = [], tag: Int64 = 0) throws -> Int64 {
    let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line,
      wheelCount: 1, wheel1: 2, wheel2: 0, wheel3: 0))
    event.flags = flag
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    event.setIntegerValueField(.eventSourceUserData, value: tag)
    #expect(!wheel.handle(event))
    return event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
  }
  #expect(try handle() == -2)
  #expect(wheel.lastFeedback == .routed(.global, reversed: true, smoothed: false))
  wheel.rules["test.app"] = .system
  #expect(try handle() == 2)
  #expect(wheel.lastFeedback == .bypass(.system))
  wheel.rules["test.app"] = .custom(WheelProfile(vertical: false, horizontal: true))
  #expect(try handle() == 2)
  #expect(wheel.lastFeedback == .routed(.app, reversed: false, smoothed: false))
  #expect(try handle(.maskControl) == 2)
  #expect(wheel.lastFeedback == .bypass(.modifier))
  wheel.rules.remove("test.app")
  wheel.rules.allowlist = true
  #expect(try handle() == 2)
  #expect(wheel.lastFeedback == .bypass(.excluded))
  wheel.rules.allowlist = false
  #expect(try handle(tag: ScrollDriver.tag) == 2)
  #expect(try handle(tag: Wheel.tag) == 2)
  #expect(wheel.lastFeedback == .bypass(.excluded))
  wheel.stop()
  #expect(wheel.lastFeedback == nil)
}
