import Foundation
import Testing

@testable import Qiqiao

struct WheelDeviceTests {
  private func device(
    _ id: UInt64, vendor: Int = 0x046d, product: Int = 0xc52b, transport: String = "USB",
    name: String = "测试鼠标"
  ) -> WheelDevice {
    WheelDevice(connection: id, vendor: vendor, product: product, transport: transport, name: name)
  }

  @Test func keyIsCanonicalAndIndependentOfDisplayNameOrConnection() throws {
    let mouse = device(1, name: " \t中文\n鼠标\u{202e}\u{0} ")
    #expect(mouse.id == 1 && mouse.name == "中文 鼠标")
    #expect(mouse.key == "usb-046d-c52b")
    #expect(mouse.key == device(2, transport: "usb", name: "别名").key)
    #expect(device(3, transport: "Bluetooth").key == "bluetooth-046d-c52b")
    #expect(device(4, transport: "Bluetooth Low Energy").key == "ble-046d-c52b")
    #expect(device(5, name: "\u{0}\u{200b}\t").name == "未命名鼠标")
    #expect(device(6, name: String(repeating: "名", count: 500)).name.count <= 64)
    for transport in ["USB", "Bluetooth", "BluetoothLE", "BLE"] {
      let key = try #require(device(7, vendor: 1, product: 65535, transport: transport).key)
      #expect(WheelDevice.validKey(key) && !key.contains(":"))
    }
  }

  @Test func rejectsInvalidIdentityAndNoncanonicalKeys() {
    for bad in [Int.min, -1, 0, 65536, Int.max] {
      #expect(device(1, vendor: bad).key == nil)
      #expect(device(1, product: bad).key == nil)
    }
    #expect(device(0).key == nil)
    for transport in ["", "Unknown", "USB:1", "ＵＳＢ", "USB\n"] {
      #expect(device(1, transport: transport).key == nil)
    }
    for key in [
      "USB-046d-c52b", "usb-046D-c52b", "usb:046d:c52b", "usb-46d-c52b", "usb-0000-0001",
      "usb-0001-0000", "usb-0001--abcd", "usb-0001-123g", "usb-0001-１２３４",
      "usb-0001-abcd\n", "usb-0001-abcd-", "unknown-0001-abcd", "ble-0001-+123",
    ] { #expect(!WheelDevice.validKey(key)) }
  }

  @Test func exactAxisAndTimestampConsumedOnlyOnce() {
    var matcher = WheelDeviceMatcher()
    let first = device(1)
    let second = device(2, product: 99)
    matcher.replace([first, second])
    matcher.sample(connection: 1, nanoseconds: 10, horizontal: false)
    matcher.sample(connection: 2, nanoseconds: 11, horizontal: true)
    let near = matcher.take(nanoseconds: 9, horizontal: false)
    let hit = matcher.take(nanoseconds: 10, horizontal: false)
    let next = matcher.take(nanoseconds: 11, horizontal: true)
    #expect(near == nil && hit == first && next == second)
    matcher.sample(connection: 2, nanoseconds: 11, horizontal: true)
    let replay = matcher.take(nanoseconds: 11, horizontal: true)
    #expect(replay == nil)
    matcher.sample(connection: 1, nanoseconds: 12, horizontal: false)
    let wrongAxis = matcher.take(nanoseconds: 12, horizontal: true)
    let retried = matcher.take(nanoseconds: 12, horizontal: false)
    #expect(wrongAxis == nil && retried == nil)
  }

  @Test func collisionsAndUnknownConnectionsNeverGuess() {
    let a = device(1)
    let b = device(2, product: 42)
    let twin = device(3)
    var matcher = WheelDeviceMatcher()
    matcher.replace([a, b, twin])
    #expect(matcher.devices.count == 3)
    matcher.sample(connection: 1, nanoseconds: 1, horizontal: false)
    matcher.sample(connection: 2, nanoseconds: 2, horizontal: true)
    let duplicate = matcher.take(nanoseconds: 1, horizontal: false)
    let unique = matcher.take(nanoseconds: 2, horizontal: true)
    #expect(duplicate == nil && unique == b)
    matcher.replace([a, b])
    var stamp: UInt64 = 10
    for (one, two, horizontal) in [(1, 2, true), (1, 1, false), (1, 99, false), (99, 1, false)] {
      matcher.sample(connection: UInt64(one), nanoseconds: stamp, horizontal: false)
      matcher.sample(connection: UInt64(two), nanoseconds: stamp, horizontal: horizontal)
      let hit = matcher.take(nanoseconds: stamp, horizontal: false)
      #expect(hit == nil)
      stamp += 1
    }
  }

  @Test func replacementInvalidatesQueuedSamplesAndLateArrivals() {
    var matcher = WheelDeviceMatcher()
    matcher.replace([device(1)])
    matcher.sample(connection: 1, nanoseconds: 10, horizontal: true)
    matcher.replace([device(2)])
    matcher.sample(connection: 2, nanoseconds: 10, horizontal: true)
    let stale = matcher.take(nanoseconds: 10, horizontal: true)
    #expect(stale == nil)
    matcher.replace([device(1), device(1, product: 3)])
    #expect(matcher.devices.isEmpty)
    matcher.replace((1...129).map { device(UInt64($0), product: $0) })
    #expect(matcher.devices.isEmpty)
    matcher.replace([device(2)])
    let early = matcher.take(nanoseconds: 11, horizontal: true)
    matcher.sample(connection: 2, nanoseconds: 11, horizontal: true)
    let late = matcher.take(nanoseconds: 11, horizontal: true)
    #expect(early == nil && late == nil)
  }

  @Test func boundedSamplesExpireEvenWhenNoMoreEventsArrive() async throws {
    var matcher = WheelDeviceMatcher()
    matcher.replace([device(1)])
    for stamp in UInt64(1)...33 {
      matcher.sample(connection: 1, nanoseconds: stamp, horizontal: false)
    }
    let evicted = matcher.take(nanoseconds: 1, horizontal: false)
    #expect(evicted == nil)
    matcher.sample(connection: 1, nanoseconds: 40_000_000, horizontal: false)
    let aged = matcher.take(nanoseconds: 33, horizontal: false)
    #expect(aged == nil)
    try await Task.sleep(for: .milliseconds(50))
    let expired = matcher.take(nanoseconds: 40_000_000, horizontal: false)
    #expect(expired == nil)
    matcher.sample(connection: 1, nanoseconds: .max, horizontal: true)
    let latest = matcher.take(nanoseconds: .max, horizontal: true)
    #expect(latest == device(1))
  }
}
