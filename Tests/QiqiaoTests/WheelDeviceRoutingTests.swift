import CoreGraphics
import Foundation
import Testing

@testable import Qiqiao

@MainActor private struct DeviceRoute {
  let a = WheelDevice(connection: 1, vendor: 0x046d, product: 0xc52b, transport: "USB", name: "Private A")
  let b = WheelDevice(connection: 2, vendor: 0x046d, product: 0xc52c, transport: "USB", name: "Private B")
  let twin = WheelDevice(connection: 3, vendor: 0x046d, product: 0xc52b, transport: "USB", name: "Private C")
  let key = "usb-046d-c52b"
  let wheel = Wheel(
    canPost: { true }, foreground: { .init(pid: 17, id: "local.Test") },
    destination: { WheelDestination(window: 4, foreground: 17) })

  init() {
    wheel.vertical = false
    wheel.deviceProfiles = [key: WheelProfile(horizontal: true)]
    wheel.replaceDevices([a, b])
  }

  func sample(_ tick: UInt64, _ connection: UInt64 = 1, horizontal: Bool = false) {
    wheel.sampleDevice(connection: connection, nanoseconds: tick, horizontal: horizontal)
  }

  func event(_ tick: UInt64, x: Int32 = 0, y: Int32 = 3) throws -> CGEvent {
    let value = try #require(
      CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0))
    value.flags = []
    value.timestamp = tick
    value.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    value.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 10 * Int64(y))
    value.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: 10 * Int64(x))
    return value
  }

  // CoreGraphics initialization may take longer than the 32 ms matcher lifetime.
  // Build fixtures before sampling, as in the sandbox device study.
  func sampled(
    _ tick: UInt64, _ connection: UInt64 = 1, horizontal: Bool = false,
    x: Int32 = 0, y: Int32 = 3
  ) throws -> CGEvent {
    let value = try event(tick, x: x, y: y)
    sample(tick, connection, horizontal: horizontal)
    return value
  }

  func check(_ event: CGEvent, y: Int64 = 30, x: Int64 = 0) {
    let handled = wheel.handle(event)
    #expect(!handled)
    #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == y)
    #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == x)
  }
}

@MainActor @Test func wheelDeviceRoutingRequiresExactSingleUseStampAndAxis() throws {
  let f = DeviceRoute()
  defer { f.wheel.stop() }
  f.check(try f.sampled(100), y: -30)
  f.check(try f.sampled(100))
  f.sample(200)
  f.check(try f.event(201))
  f.check(try f.event(300))
  f.check(try f.sampled(300))
  f.check(try f.sampled(400, horizontal: true))
  f.check(try f.sampled(500, horizontal: true, x: 2, y: 0), y: 0, x: -20)
  f.check(try f.sampled(600, x: 2), x: 20)
}

@MainActor @Test func wheelDeviceRoutingBlocksUnknownAndAmbiguousEvenWithActiveGlobal() throws {
  let f = DeviceRoute()
  defer { f.wheel.stop() }
  f.wheel.vertical = true
  f.check(try f.event(100))
  f.check(try f.sampled(200, 99))
  let ambiguous = try f.event(300)
  f.sample(300, f.a.id)
  f.sample(300, f.b.id)
  f.check(ambiguous)
  f.wheel.replaceDevices([f.a, f.twin, f.b])
  f.check(try f.sampled(400))
  f.check(try f.sampled(500, f.b.id), y: -30)
  f.wheel.replaceDevices([f.twin])
  f.check(try f.sampled(600, f.twin.id), y: -30)
}

@MainActor @Test func wheelDeviceRoutingRespectsAppOverridesAndAllowlist() throws {
  let f = DeviceRoute()
  defer { f.wheel.stop() }
  f.wheel.rules["local.test"] = .system
  f.check(try f.sampled(100))
  f.wheel.rules["local.test"] = .custom(WheelProfile(vertical: false, horizontal: true))
  f.check(try f.sampled(200))
  f.wheel.rules["local.test"] = .custom(WheelProfile())
  f.check(try f.sampled(300, f.b.id), y: -30)
  f.check(try f.event(400))
  f.wheel.rules.allowlist = true
  f.wheel.rules.remove("local.test")
  f.check(try f.sampled(500))
  f.wheel.rules["local.test"] = .inherit
  f.check(try f.sampled(600), y: -30)
}

@MainActor @Test func wheelDeviceHotplugDiscardsSamplesAndMotionAcrossIdenticalProfiles() throws {
  let f = DeviceRoute()
  defer { f.wheel.stop() }
  let smooth = WheelProfile(smoothY: true)
  let key = try #require(f.b.key)
  f.wheel.deviceProfiles = [f.key: smooth, key: smooth]
  let first = try f.sampled(100)
  #expect(f.wheel.handle(first))
  #expect(f.wheel.motionDevice == f.a.id)
  #expect(f.wheel.pendingMotion)
  let second = try f.sampled(200, f.b.id)
  #expect(f.wheel.handle(second))
  #expect(f.wheel.motionDevice == f.b.id)
  f.sample(300)
  f.wheel.replaceDevices([f.a])
  #expect(!f.wheel.pendingMotion)
  #expect(f.wheel.motionDevice == nil)
  f.check(try f.event(300))
  f.check(try f.sampled(400, f.b.id))
  let resumed = try f.sampled(500)
  #expect(f.wheel.handle(resumed))
  #expect(f.wheel.motionDevice == f.a.id)
  f.wheel.replaceDevices([])
  #expect(!f.wheel.pendingMotion)
  #expect(f.wheel.motionDevice == nil)
  #expect(!f.wheel.enabled)
}

@MainActor @Test func wheelDevicePresetReplaysWithoutNamesAndKeepsLegacyUnconfiguredRouting() throws {
  let f = DeviceRoute()
  defer { f.wheel.stop() }
  let new = WheelPreset(profile: f.wheel.profile, rules: f.wheel.rules, devices: f.wheel.deviceProfiles)
  let bytes = try new.encoded()
  let json = String(decoding: bytes, as: UTF8.self)
  #expect(json.contains(#""version":2"#))
  #expect(!json.contains("Private"))
  #expect(!json.contains("connection"))
  let decoded = try WheelPreset.decode(bytes)
  #expect(decoded == new)
  f.wheel.deviceProfiles = decoded.devices
  f.check(try f.sampled(100), y: -30)
  let old = WheelPreset(profile: WheelProfile(), rules: WheelRules())
  let v1 = try old.encoded()
  #expect(String(decoding: v1, as: UTF8.self).contains(#""version":1"#))
  f.wheel.deviceProfiles = try WheelPreset.decode(v1).devices
  f.wheel.vertical = true
  f.check(try f.event(200), y: -30)
}

@MainActor @Test func wheelDeviceExpiredInputFallsBackWithoutStartingMotion() async throws {
  let f = DeviceRoute()
  defer { f.wheel.stop() }
  f.wheel.deviceProfiles = [f.key: WheelProfile(smoothY: true)]
  let delayed = try f.sampled(100)
  try await Task.sleep(for: .milliseconds(50))
  f.check(delayed)
  #expect(f.wheel.motionDevice == nil && !f.wheel.pendingMotion)
  let fresh = try f.sampled(200)
  #expect(f.wheel.handle(fresh))
  #expect(f.wheel.motionDevice == f.a.id && f.wheel.pendingMotion)
}

@MainActor @Test func wheelDeviceSameStampDoesNotReuseMotionForUnassignedInput() throws {
  let f = DeviceRoute()
  defer { f.wheel.stop() }
  let key = try #require(f.b.key)
  f.wheel.deviceProfiles[key] = WheelProfile(smoothY: true)
  let second = try f.event(100, y: -2)
  let first = try f.sampled(100, f.b.id)
  #expect(f.wheel.handle(first))
  #expect(f.wheel.motionDevice == f.b.id && f.wheel.pendingMotion)
  // No pulse has run. The first delta can be lost here. Only the second
  // event's native delivery and isolation from the old motion are asserted.
  f.check(second, y: -20)
  #expect(f.wheel.motionDevice == nil && !f.wheel.pendingMotion && f.wheel.lastWheelDevice == nil)
  f.check(try f.sampled(101), y: -30)
}
