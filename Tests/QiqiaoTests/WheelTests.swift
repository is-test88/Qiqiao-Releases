import CoreGraphics
import Testing

@testable import Qiqiao

@MainActor @Test func wheelRefusalRemainsVisibleUntilRetryOrReset() {
  let wheel = Wheel()
  wheel.damagedPreset = true
  let damaged = wheel.start()
  #expect(!wheel.enabled && wheel.recovery == damaged)
  wheel.damagedPreset = false
  wheel.editingDevices = true
  let editing = wheel.start()
  #expect(editing != damaged && wheel.recovery == editing)
  wheel.foregroundChanged()
  wheel.deviceProfiles = ["usb-0001-0002": WheelProfile()]
  wheel.suspendForSessionChange()
  wheel.yieldToMouseTool()
  #expect(!wheel.editingDevices)
  #expect(wheel.recovery == editing && wheel.trial.remaining == 0)
  wheel.stop()
  #expect(wheel.recovery == nil)
}

@Test func smoothConservesDistance() {
  for feel in WheelFeel.allCases {
    var motion = WheelMotion()
    var total = 0
    for i in 0...100 {
      let time = Double(i) / 120
      if i < 30 { motion.add(-13, at: time) }
      total += motion.take(at: time, feel: feel)
    }
    #expect(total == -390)
    #expect(motion.remaining == 0)
  }
}
@Test func wheelStopsAtWindowAndDirectionChange() {
  var buffer = WheelBuffer()
  let target = WheelDestination(window: 3, foreground: 7)
  buffer.add(x: 300, y: 42, target: target, at: 0)
  buffer.add(x: -20, y: 0, target: target, at: 0.01)
  let d = buffer.take(target: target, at: 0.3, feel: .quick)
  #expect(d.x == -20 && d.y == 42)
  buffer.add(x: 0, y: 120, target: target, at: 1)
  #expect(
    buffer.take(target: WheelDestination(window: 4, foreground: 7), at: 2, feel: .standard).y == 0)
  #expect(!buffer.active)
}
@Test func wheelIgnoresTaggedAndModifiedInput() throws {
  let e = try #require(
    CGEvent(
      scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 2, wheel2: 4, wheel3: 0))
  e.flags = []
  Wheel.reverse(e, vertical: false, horizontal: true)
  #expect(e.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 2)
  #expect(e.getIntegerValueField(.scrollWheelEventDeltaAxis2) == -4)
  e.flags = [.maskCommand]
  #expect(!Wheel.eligible(e))
  e.flags = []
  e.setIntegerValueField(.eventSourceUserData, value: Wheel.tag)
  #expect(!Wheel.eligible(e))
}

@MainActor @Test func deniedSmoothPassesOriginalWheelThrough() throws {
  var checks = 0
  let wheel = Wheel(canPost: {
    checks += 1
    return false
  })
  let event = try #require(
    CGEvent(
      scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 3, wheel2: 0, wheel3: 0))
  event.flags = []
  event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
  wheel.smoothY = true
  #expect(!wheel.handle(event))
  #expect(event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 3)
  #expect(!wheel.enabled && wheel.recovery != nil)
  wheel.stop()
  #expect(wheel.recovery == nil)
  wheel.smoothY = false
  #expect(!wheel.handle(event))
  #expect(event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -3)
  #expect(checks == 1)
}
