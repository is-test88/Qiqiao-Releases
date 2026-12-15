import Foundation

struct WheelDevice: Identifiable, Equatable, Sendable {
  let id: UInt64
  let name: String
  let key: String?

  init(connection: UInt64, vendor: Int, product: Int, transport: String, name: String) {
    id = connection
    self.name = Self.displayName(name)
    guard connection != 0, (1...65535).contains(vendor), (1...65535).contains(product),
      transport.utf8.count <= 32, transport.utf8.allSatisfy({ $0 < 128 })
    else {
      key = nil
      return
    }
    let kind: String
    switch transport.lowercased() {
    case "usb": kind = "usb"
    case "bluetooth": kind = "bluetooth"
    case "bluetooth low energy", "bluetoothlowenergy", "bluetooth le", "bluetoothle", "ble":
      kind = "ble"
    default:
      key = nil
      return
    }
    key = kind + String(format: "-%04x-%04x", UInt32(vendor), UInt32(product))
  }

  static func validKey(_ key: String) -> Bool {
    guard key.utf8.count <= 19 else { return false }
    let parts = key.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 3, ["usb", "bluetooth", "ble"].contains(String(parts[0])) else {
      return false
    }
    return parts.dropFirst().allSatisfy { part in
      part.utf8.count == 4 && part != "0000"
        && part.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
  }

  private static func displayName(_ value: String) -> String {
    var label = ""
    for scalar in value.unicodeScalars.prefix(64) {
      let properties = scalar.properties
      if properties.isWhitespace {
        if !label.isEmpty && label.last != " " { label.append(" ") }
      } else if properties.generalCategory != .control && properties.generalCategory != .format
        && !properties.isDefaultIgnorableCodePoint && !properties.isNoncharacterCodePoint
        && scalar.value != 0xFFFC && scalar.value != 0xFFFD
      {
        label.unicodeScalars.append(scalar)
      }
    }
    if label.last == " " { label.removeLast() }
    return label.isEmpty ? "未命名鼠标" : label
  }
}

// Both event sources must supply nanoseconds in the same uptime clock domain.
// Arrival order and nearby timestamps are never used to guess a device.
struct WheelDeviceMatcher: Sendable {
  private struct Sample: Sendable {
    let stamp: UInt64
    let horizontal: Bool
    let device: WheelDevice
    let received: ContinuousClock.Instant
  }

  private(set) var devices: [WheelDevice] = []
  private var unique: [UInt64: WheelDevice] = [:]
  private var samples: [Sample] = []
  private var newest: UInt64 = 0
  private var consumed: UInt64 = 0
  private static let lifetime: UInt64 = 32_000_000
  private static let capacity = 32

  mutating func replace(_ devices: [WheelDevice]) {
    samples.removeAll(keepingCapacity: true)
    consumed = max(consumed, newest)
    unique.removeAll(keepingCapacity: true)
    self.devices = []
    // An incomplete roster cannot establish model uniqueness.
    guard devices.count <= 128, Set(devices.map(\.id)).count == devices.count else { return }
    self.devices = devices
    let groups = Dictionary(grouping: devices.compactMap(\.key), by: { $0 })
    for device in devices {
      if let key = device.key, groups[key]?.count == 1 { unique[device.id] = device }
    }
  }

  mutating func sample(connection: UInt64, nanoseconds: UInt64, horizontal: Bool) {
    guard nanoseconds > consumed else { return }
    if nanoseconds <= newest {
      // A repeated stamp is ambiguous even if one sender was unknown or on another axis.
      samples.removeAll { $0.stamp == nanoseconds }
      return
    }
    newest = nanoseconds
    samples.removeAll { nanoseconds - $0.stamp >= Self.lifetime }
    guard let device = unique[connection] else { return }
    if samples.count == Self.capacity { samples.removeFirst() }
    samples.append(
      Sample(stamp: nanoseconds, horizontal: horizontal, device: device, received: .now))
  }

  mutating func take(nanoseconds: UInt64, horizontal: Bool) -> WheelDevice? {
    guard nanoseconds > consumed else { return nil }
    // Seal misses too. Neither a late HID report nor a replay can repair a failed match.
    consumed = nanoseconds
    defer { samples.removeAll { $0.stamp <= nanoseconds } }
    guard let sample = samples.first(where: { $0.stamp == nanoseconds }),
      sample.horizontal == horizontal,
      sample.received.duration(to: .now) < .nanoseconds(Int64(Self.lifetime))
    else { return nil }
    return sample.device
  }
}
