import CoreGraphics
import Testing

@testable import Qiqiao

private func modifiedWheel(_ flags: CGEventFlags) throws -> CGEvent {
  let event = try #require(
    CGEvent(
      scrollWheelEvent2Source: nil, units: .line,
      wheelCount: 2, wheel1: 1, wheel2: 0, wheel3: 0))
  event.flags = flags
  event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
  event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 20)
  return event
}

@Test func wheelHotkeysAreExclusiveAndTemporary() throws {
  var keys = WheelKeys()
  for key in WheelKey.allCases where key != .none {
    #expect(keys.mode(flags: key.flag, smoothX: true, smoothY: true) == nil)
  }
  keys[.accelerate] = .option
  keys[.invert] = .option
  #expect(keys[.accelerate] == .none)
  for x in [false, true] {
    for y in [false, true] {
      #expect(keys.mode(flags: .maskAlternate, smoothX: x, smoothY: y) == WheelMode(x: !x, y: !y))
      #expect(keys.mode(flags: [], smoothX: x, smoothY: y) == WheelMode(x: x, y: y))
    }
  }
  keys[.invert] = .none
  #expect(keys == WheelKeys())
}

@Test func acceleratorDoublesTunedDistanceOnce() throws {
  var tuning = WheelTuning(minimum: 8, gain: 150)
  tuning.keys[.accelerate] = .option
  let event = try modifiedWheel(.maskAlternate)
  event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: -2)
  let mode = try #require(tuning.keys.mode(flags: event.flags, smoothX: true, smoothY: true))
  let d = try #require(mode.displacement(event, tuning: tuning, horizontal: false, vertical: true))
  #expect(d.x == -16 && d.y == -60)
  let oneAxis = try #require(tuning.keys.mode(flags: event.flags, smoothX: false, smoothY: true))
  #expect(oneAxis.displacement(event, tuning: tuning, horizontal: false, vertical: true) == nil)
  #expect(tuning.keys.mode(flags: event.flags, smoothX: false, smoothY: false) == nil)
}

@Test @MainActor func heldBypassAndUnrecognizedKeysLeaveOriginalIntact() throws {
  let wheel = Wheel(canPost: {
    Issue.record("旁路事件不应检查输出权限")
    return false
  })
  wheel.smoothY = true
  wheel.tuning.keys[.accelerate] = .shift
  wheel.tuning.keys[.invert] = .option
  wheel.tuning.keys[.bypass] = .command
  for flags: CGEventFlags in [
    .maskCommand, .maskControl, [.maskShift, .maskAlternate], [.maskCommand, .maskShift],
  ] {
    let event = try modifiedWheel(flags)
    #expect(!wheel.handle(event))
    #expect(event.flags == flags)
    #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 20)
  }
  for field: CGEventField in [
    .scrollWheelEventIsContinuous, .eventSourceUnixProcessID, .scrollWheelEventMomentumPhase,
  ] {
    let event = try modifiedWheel(.maskShift)
    event.setIntegerValueField(field, value: 1)
    #expect(!wheel.handle(event))
    #expect(event.flags == .maskShift)
  }
}

@Test @MainActor func invertedWheelRespectsPermissionAndKeepsDirection() throws {
  let wheel = Wheel(canPost: { false })
  wheel.tuning.keys[.invert] = .option
  let denied = try modifiedWheel(.maskAlternate)
  #expect(!wheel.handle(denied))
  #expect(wheel.recovery != nil)
  #expect(denied.flags == .maskAlternate)
  #expect(denied.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 20)
  wheel.stop()
  wheel.smoothY = true
  wheel.smoothX = true
  let direct = try modifiedWheel([.maskAlternate, .maskAlphaShift])
  #expect(!wheel.handle(direct))
  #expect(wheel.recovery == nil)
  #expect(direct.flags == .maskAlphaShift)
  #expect(direct.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -20)
  #expect(wheel.smoothX && wheel.smoothY)
}
