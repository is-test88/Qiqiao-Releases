#if PREVIEW_FIXTURES
  import CoreGraphics
  import Foundation

  @MainActor enum WheelDeviceStudy {
    static func run() throws {
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else { throw CocoaError(.fileReadNoPermission) }
      let a = WheelDevice(connection: 11, vendor: 0x046d, product: 0xc52b, transport: "USB", name: "Demo A")
      let b = WheelDevice(connection: 12, vendor: 0x046d, product: 0xc52c, transport: "USB", name: "Demo B")
      let twin = WheelDevice(connection: 13, vendor: 0x046d, product: 0xc52b, transport: "USB", name: "Demo C")
      guard let key = a.key, key == "usb-046d-c52b", twin.key == key else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let preset = WheelPreset(
        profile: WheelProfile(vertical: false), rules: WheelRules(), devices: [key: WheelProfile()])
      let bytes = try preset.encoded()
      let decoded = try WheelPreset.decode(bytes)
      guard decoded == preset, String(decoding: bytes, as: UTF8.self).contains(#""version":2"#)
      else { throw CocoaError(.fileReadCorruptFile) }

      // Never start the monitor or event tap. All routing stays in this synchronous
      // main actor turn, with synthetic output permission and a fixed destination.
      let wheel = Wheel(
        canPost: { true }, foreground: { .init(pid: 8, id: "local.fixture") },
        destination: { WheelDestination(window: 1, foreground: 8) })
      defer { wheel.stop() }
      wheel.vertical = decoded.profile.vertical
      wheel.deviceProfiles = decoded.devices
      func input(_ connection: UInt64, _ timestamp: UInt64) throws -> CGEvent {
        guard let event = CGEvent(
          scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 3, wheel2: 0, wheel3: 0)
        else { throw CocoaError(.fileReadUnknown) }
        event.flags = []
        event.timestamp = timestamp
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 30)
        wheel.sampleDevice(connection: connection, nanoseconds: timestamp, horizontal: false)
        return event
      }
      wheel.replaceDevices([a, b])
      let matched = try input(a.id, 1_000_000_000)
      guard !wheel.handle(matched), matched.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -30
      else { throw CocoaError(.fileReadCorruptFile) }
      wheel.vertical = true
      wheel.replaceDevices([a, twin])
      let ambiguous = try input(a.id, 2_000_000_000)
      guard !wheel.handle(ambiguous), ambiguous.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 30
      else { throw CocoaError(.fileReadCorruptFile) }
      wheel.deviceProfiles[key] = WheelProfile(smoothY: true)
      wheel.replaceDevices([a, b])
      let first = try input(a.id, 3_000_000_000)
      guard wheel.handle(first), wheel.motionDevice == a.id, wheel.pendingMotion else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let second = try input(b.id, 4_000_000_000)
      guard !wheel.handle(second), second.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -30,
        wheel.motionDevice == nil, !wheel.pendingMotion, !wheel.enabled
      else { throw CocoaError(.fileReadCorruptFile) }
      print("wheel-devices sandbox=1 synthetic=1 hid=off tap=off matched=1 ambiguous=blocked switch=reset v2=verified")
    }
  }
#endif
