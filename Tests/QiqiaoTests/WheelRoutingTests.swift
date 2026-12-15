import CoreGraphics
import Testing

@testable import Qiqiao

@MainActor private final class WheelFixture {
  var app: Wheel.Foreground? = .init(pid: 13, id: "local.TEST")
  var target = WheelDestination(window: 9, foreground: 13)
  var post = true
  var checks = 0
  func wheel() -> Wheel {
    Wheel(
      canPost: {
        self.checks += 1
        return self.post
      }, foreground: { self.app }, destination: { self.target })
  }
  func event(_ flags: CGEventFlags = []) throws -> CGEvent {
    let event = try #require(
      CGEvent(
        scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 3, wheel2: 2, wheel3: 0))
    event.flags = flags
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 30)
    event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: 20)
    return event
  }
}

@MainActor @Test func appWheelUnlistedAndUnknownStayNative() throws {
  let f = WheelFixture()
  let wheel = f.wheel()
  wheel.smoothX = true
  wheel.smoothY = true
  wheel.tuning.keys[.accelerate] = .option
  wheel.rules.allowlist = true
  wheel.rules["local.other"] = .inherit
  for app in [f.app, nil, Wheel.Foreground(pid: 13, id: nil)] {
    f.app = app
    let event = try f.event(.maskAlternate)
    #expect(!wheel.handle(event))
    #expect(event.flags == .maskAlternate)
    #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 30)
    #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == 20)
  }
  #expect(f.checks == 0)
}

@MainActor @Test func appWheelCustomAndSystemOverrideGlobal() throws {
  let f = WheelFixture()
  let wheel = f.wheel()
  wheel.rules["local.test"] = .custom(WheelProfile(vertical: false, horizontal: true))
  let custom = try f.event()
  #expect(!wheel.handle(custom))
  #expect(custom.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 30)
  #expect(custom.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == -20)
  wheel.rules["local.test"] = .system
  let native = try f.event()
  #expect(!wheel.handle(native))
  #expect(native.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 30)
  wheel.rules["local.test"] = .inherit
  let global = try f.event()
  #expect(!wheel.handle(global))
  #expect(global.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -30)
  #expect(f.checks == 0)
}

@MainActor @Test func appWheelMotionCannotSurviveSwitchOrRuleEdit() throws {
  let f = WheelFixture()
  let wheel = f.wheel()
  defer { wheel.stop() }
  var profile = WheelProfile(smoothY: true, smoothX: true)
  profile.tuning.keys[.accelerate] = .shift
  wheel.rules["local.test"] = .custom(profile)
  let first = try f.event(.maskShift)
  #expect(wheel.handle(first))
  #expect(wheel.pendingMotion)
  wheel.foregroundChanged()
  #expect(!wheel.pendingMotion)
  let second = try f.event()
  #expect(wheel.handle(second))
  wheel.rules["local.test"] = .system
  #expect(!wheel.pendingMotion)
  wheel.rules["local.test"] = .custom(profile)
  f.target = WheelDestination(window: 9, foreground: 99)
  let stale = try f.event(.maskShift)
  #expect(!wheel.handle(stale))
  #expect(stale.flags == .maskShift)
  #expect(!wheel.pendingMotion)
  f.post = false
  f.target = WheelDestination(window: 9, foreground: 13)
  let denied = try f.event(.maskShift)
  #expect(!wheel.handle(denied))
  #expect(wheel.recovery != nil)
  #expect(denied.flags == .maskShift)
  #expect(denied.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 30)
}
