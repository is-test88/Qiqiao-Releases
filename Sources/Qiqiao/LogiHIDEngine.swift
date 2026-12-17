#if !QIQIAO_STORE
  import AppKit
  import Foundation
  import IOKit.hid

  /// Supported HID++ 2.0 feature IDs used by Logitech mice (e.g., MX Master 3S via Bolt / BLE).
  enum LogiHIDFeature: UInt16, Sendable {
    case root = 0x0000
    case featureSet = 0x0001
    case deviceName = 0x0005
    case batteryStatus = 0x1000
    case unifiedBattery = 0x1004
    case changeHost = 0x1814
    case hostsInfo = 0x1815
    case reprogControlsV4 = 0x1B04
    case smartShift = 0x2110
    case smartShiftEnhanced = 0x2111
    case hiResWheel = 0x2121
    case adjustableDPI = 0x2201
  }

  enum LogiConnectionKind: String, Sendable, Equatable {
    case bolt = "Logi Bolt 接收器"
    case unifying = "Unifying 接收器"
    case bluetooth = "蓝牙直连"
    case usb = "USB 有线"
    case generic = "通用鼠标"
  }

  enum LogiSmartShiftMode: String, CaseIterable, Sendable, Equatable {
    case ratchet = "分段棘轮"
    case freeSpin = "无极疾速"
    case auto = "SmartShift 自动"

    var wireValue: UInt8 {
      switch self {
      case .ratchet: 2
      case .freeSpin: 1
      case .auto: 2
      }
    }
  }

  struct LogiHostChannel: Identifiable, Equatable, Sendable {
    let index: Int // 1-based display channel (1, 2, 3)
    let name: String
    let paired: Bool
    let current: Bool
    var id: Int { index }
  }

  struct LogiHardwareSnapshot: Equatable, Sendable {
    var dpi: Int?
    var dpiMin: Int = 200
    var dpiMax: Int = 8000
    var dpiStep: Int = 50
    var smartShiftMode: LogiSmartShiftMode?
    var smartShiftSensitivity: Int? // 1...100
    var hiResWheel: Bool?
    var wheelInvertHardware: Bool?
  }

  struct LogiDevice: Identifiable, Equatable, Sendable {
    let id: String // Unique per physical transport + slot/serial so dual same-model mice stay distinct
    let modelName: String
    let connection: LogiConnectionKind
    let slotIndex: UInt8? // 1...6 for receiver devices, nil/0xFF for Bluetooth/USB direct
    let vendorID: Int
    let productID: Int
    let supportedHIDPP: Bool
    var awake: Bool
    var batteryPercent: Int?
    var charging: Bool
    var isCurrent: Bool
    var capabilities: Set<LogiHIDFeature>
    var hardware: LogiHardwareSnapshot
    var hostChannels: [LogiHostChannel]
    var firmwareNote: String {
      supportedHIDPP ? "DPI 与 SmartShift 更改会保存在鼠标硬件中；七巧滚轮手感仅作用于本机软件层，不与硬件叠加。"
        : "此设备不支持 HID++ 硬件直控，仍可使用七巧通用滚轮增强与中键/侧键映射。"
    }
  }

  enum LogiHIDError: Error, Equatable, LocalizedError {
    case permissionDenied
    case conflictSoftware(String)
    case deviceAsleep
    case deviceDisconnected
    case deviceIdentityChanged
    case unsupportedFeature
    case readbackMismatch(expected: String, actual: String)
    case transportFailure(String)

    var errorDescription: String? {
      switch self {
      case .permissionDenied:
        "需要「输入监控」权限才能读取和调节罗技鼠标硬件参数。"
      case .conflictSoftware(let app):
        "检测到「\(app)」正在接管鼠标设置，七巧已停止写入以避免争抢。如需由七巧直控，请先自行退出该软件。"
      case .deviceAsleep:
        "鼠标当前已休眠，请移动鼠标唤醒后点刷新重试。"
      case .deviceDisconnected:
        "鼠标已断开连接，请检查接收器、蓝牙或切回当前主机通道。"
      case .deviceIdentityChanged:
        "检测到设备身份已变化，已取消本次写入以防误写到其他鼠标。"
      case .unsupportedFeature:
        "该型号鼠标不支持此硬件调节项。"
      case .readbackMismatch(let expected, let actual):
        "硬件回读值与目标不一致（期望 \(expected)，实值 \(actual)），可重试。"
      case .transportFailure(let detail):
        "与鼠标通信失败：\(detail)"
      }
    }
  }

  /// Protocol abstraction allowing native IOKit HID++ 2.0 I/O in production and deterministic mocks in tests.
  protocol LogiHIDTransport: Sendable {
    func checkPermission() -> Bool
    func discoverDevices() async throws -> [LogiDevice]
    func writeDPI(_ dpi: Int, to device: LogiDevice) async throws -> Int
    func writeSmartShift(mode: LogiSmartShiftMode, sensitivity: Int, to device: LogiDevice) async throws -> (LogiSmartShiftMode, Int)
    func switchHost(channel: Int, on device: LogiDevice) async throws
  }

  /// Detects competing Logitech / mouse control software without terminating or uninstalling them.
  enum LogiConflictDetector {
    static let competingBundles: [(prefix: String, displayName: String)] = [
      ("com.logi.optionsplus", "Logi Options+"),
      ("com.logitech.manager", "Logi Options"),
      ("com.logitech.ghub", "Logitech G HUB"),
      ("org.openlogi", "OpenLogi"),
      ("com.openlogi", "OpenLogi"),
      ("jp.plentycom.SteerMouse", "SteerMouse"),
      ("com.naotaka.BetterMouse", "BetterMouse"),
    ]

    static func activeConflict(running: [(bundle: String, name: String)]) -> String? {
      for app in running {
        let lower = app.bundle.lowercased()
        let nameLower = app.name.lowercased()
        if let match = competingBundles.first(where: { lower.hasPrefix($0.prefix.lowercased()) }) {
          return match.displayName
        }
        if nameLower.contains("logi options") || nameLower.contains("logioptionsplus") || nameLower.contains("openlogi") {
          return app.name
        }
      }
      return nil
    }

    @MainActor static func liveConflict() -> String? {
      let running = NSWorkspace.shared.runningApplications
        .filter { !$0.isTerminated }
        .map { (bundle: $0.bundleIdentifier ?? "", name: $0.localizedName ?? "") }
      return activeConflict(running: running)
    }
  }

  /// Synchronous IOKit HID++ 2.0 report transceiver bound to a single opened `IOHIDDevice`.
  private final class LogiHIDPPSession {
    private let device: IOHIDDevice
    private let buffer: UnsafeMutablePointer<UInt8>
    private let bufferLength = 64
    private var responses: [[UInt8]] = []
    private var swCounter: UInt8 = 1

    init(device: IOHIDDevice) {
      self.device = device
      self.buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
      self.buffer.initialize(repeating: 0, count: 64)
      IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
      let ctx = Unmanaged.passUnretained(self).toOpaque()
      IOHIDDeviceRegisterInputReportCallback(
        device,
        buffer,
        bufferLength,
        { context, _, _, _, _, report, length in
          guard let context, length > 0 else { return }
          let session = Unmanaged<LogiHIDPPSession>.fromOpaque(context).takeUnretainedValue()
          session.responses.append(Array(UnsafeBufferPointer(start: report, count: length)))
        },
        ctx
      )
    }

    deinit {
      IOHIDDeviceRegisterInputReportCallback(device, buffer, bufferLength, nil, nil)
      IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
      buffer.deallocate()
    }

    private func nextSwID() -> UInt8 {
      let current = swCounter
      swCounter = (swCounter % 15) + 1
      return current
    }

    /// Sends a 20-byte HID++ 2.0 long report and waits for the matching reply or error frame.
    func request(
      deviceIndex: UInt8, featureIndex: UInt8, functionID: UInt8,
      params: [UInt8] = [], timeout: TimeInterval = 0.35
    ) -> [UInt8]? {
      let swID = nextSwID()
      var packet = [UInt8](repeating: 0, count: 20)
      packet[0] = NativeLogiHIDTransport.hidppLongReportID
      packet[1] = deviceIndex
      packet[2] = featureIndex
      packet[3] = ((functionID & 0x0F) << 4) | (swID & 0x0F)
      for i in 0..<min(16, params.count) { packet[4 + i] = params[i] }

      responses.removeAll(keepingCapacity: true)
      let kr = packet.withUnsafeBufferPointer { buf in
        IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(packet[0]), buf.baseAddress!, buf.count)
      }
      guard kr == kIOReturnSuccess else { return nil }

      let deadline = Date().addingTimeInterval(timeout)
      while Date() < deadline {
        CFRunLoopRunInMode(.defaultMode, 0.015, true)
        if let hit = responses.first(where: { r in
          guard r.count >= 5 else { return false }
          if r[0] == NativeLogiHIDTransport.hidppLongReportID
            && r[1] == deviceIndex && r[2] == featureIndex && r[3] == packet[3]
          { return true }
          if r[0] == NativeLogiHIDTransport.hidppLongReportID
            && r[1] == deviceIndex && r[2] == 0xFF && r[3] == featureIndex && r[4] == packet[3]
          { return true }
          if r[0] == NativeLogiHIDTransport.hidppShortReportID
            && r[1] == deviceIndex && r[2] == 0x8F
          { return true }
          return false
        }) {
          return hit
        }
      }
      return nil
    }

    func sendWithoutReply(deviceIndex: UInt8, featureIndex: UInt8, functionID: UInt8, params: [UInt8] = []) -> Bool {
      let swID = nextSwID()
      var packet = [UInt8](repeating: 0, count: 20)
      packet[0] = NativeLogiHIDTransport.hidppLongReportID
      packet[1] = deviceIndex
      packet[2] = featureIndex
      packet[3] = ((functionID & 0x0F) << 4) | (swID & 0x0F)
      for i in 0..<min(16, params.count) { packet[4 + i] = params[i] }
      let kr = packet.withUnsafeBufferPointer { buf in
        IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(packet[0]), buf.baseAddress!, buf.count)
      }
      return kr == kIOReturnSuccess
    }

    func readBoltPairedDevice(slot: UInt8) -> (wpid: Int, serialHex: String, name: String)? {
      // Bolt receiver HID++ 1.0 long register 0xB5:
      // sub 0x50+slot -> pairing info: [11, ff, 83, b5, 50+slot, kind, wpidLo, wpidHi, s0, s1, s2, s3, ...]
      var pkt = [UInt8](repeating: 0, count: 7)
      pkt[0] = NativeLogiHIDTransport.hidppShortReportID
      pkt[1] = 0xFF
      pkt[2] = 0x83
      pkt[3] = 0xB5
      pkt[4] = 0x50 + slot
      responses.removeAll(keepingCapacity: true)
      let kr = pkt.withUnsafeBufferPointer { buf in
        IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(pkt[0]), buf.baseAddress!, buf.count)
      }
      guard kr == kIOReturnSuccess else { return nil }
      let deadline = Date().addingTimeInterval(0.25)
      var pairing: [UInt8]?
      while Date() < deadline {
        CFRunLoopRunInMode(.defaultMode, 0.015, true)
        if let hit = responses.first(where: { r in
          (r.count >= 12 && r[0] == 0x11 && r[1] == 0xFF && r[2] == 0x83 && r[3] == 0xB5 && r[4] == 0x50 + slot)
            || (r.count >= 6 && r[0] == 0x10 && r[1] == 0xFF && r[2] == 0x8F && r[3] == 0x83 && r[4] == 0xB5)
        }) {
          pairing = hit
          break
        }
      }
      guard let p = pairing, p[0] == 0x11, p.count >= 12 else { return nil }
      let wpid = Int(p[6]) | (Int(p[7]) << 8)
      let serialHex = p[8...11].map { String(format: "%02x", $0) }.joined()

      // sub 0x60+slot, offset 0x01 -> friendly name: [11, ff, 83, b5, 60+slot, 01, len, bytes...]
      pkt[4] = 0x60 + slot
      pkt[5] = 0x01
      responses.removeAll(keepingCapacity: true)
      var name = "Logitech 设备"
      let krName = pkt.withUnsafeBufferPointer { buf in
        IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(pkt[0]), buf.baseAddress!, buf.count)
      }
      if krName == kIOReturnSuccess {
        let dl2 = Date().addingTimeInterval(0.25)
        while Date() < dl2 {
          CFRunLoopRunInMode(.defaultMode, 0.015, true)
          if let nr = responses.first(where: { r in
            r.count >= 8 && r[0] == 0x11 && r[1] == 0xFF && r[2] == 0x83 && r[3] == 0xB5 && r[4] == 0x60 + slot
          }) {
            let len = min(Int(nr[6]), nr.count - 7)
            if len > 0,
              let decoded = String(bytes: nr[7..<(7 + len)], encoding: .utf8)?
                .trimmingCharacters(in: .controlCharacters.union(.whitespaces)),
              !decoded.isEmpty
            {
              name = decoded
            }
            break
          }
        }
      }
      return (wpid, serialHex, name)
    }

    func ping(deviceIndex: UInt8, attempts: Int = 4) -> Bool {
      // Bolt mice in low-power sniff mode frequently drop the first HID++ frame while
      // waking the radio link, then reply in ~10-25ms on the next frame.
      for attempt in 0..<max(1, attempts) {
        if attempt > 0 { Thread.sleep(forTimeInterval: 0.03) }
        let timeout: TimeInterval = attempt == 0 ? 0.25 : 0.30
        if let resp = request(
          deviceIndex: deviceIndex, featureIndex: 0x00, functionID: 0x01,
          params: [0, 0, 0xAA], timeout: timeout
        ) {
          if resp[0] == NativeLogiHIDTransport.hidppLongReportID
            && resp[2] != 0xFF && resp[2] != 0x8F
            && resp.count >= 7 && resp[6] == 0xAA
          {
            return true
          }
          // HID++ 1.0 ERR_UNKNOWN_DEVICE (0x09) means empty slot; no need to retry.
          if resp[0] == NativeLogiHIDTransport.hidppShortReportID
            && resp[2] == 0x8F && resp.count >= 6 && resp[5] == 0x09
          {
            return false
          }
        }
      }
      return false
    }

    func featureIndex(for feature: LogiHIDFeature, deviceIndex: UInt8) -> UInt8? {
      let raw = feature.rawValue
      guard let resp = request(
        deviceIndex: deviceIndex, featureIndex: 0x00, functionID: 0x00,
        params: [UInt8((raw >> 8) & 0xFF), UInt8(raw & 0xFF)]
      ), resp[2] != 0xFF, resp[2] != 0x8F, resp.count >= 5, resp[4] != 0 else { return nil }
      return resp[4]
    }

    func readDeviceName(deviceIndex: UInt8, featureIdx: UInt8) -> String? {
      guard let lenResp = request(deviceIndex: deviceIndex, featureIndex: featureIdx, functionID: 0x00),
        lenResp[2] != 0xFF, lenResp.count >= 5
      else { return nil }
      let total = Int(lenResp[4])
      guard total > 0, total <= 64 else { return nil }
      var bytes: [UInt8] = []
      while bytes.count < total {
        guard let chunk = request(
          deviceIndex: deviceIndex, featureIndex: featureIdx, functionID: 0x01,
          params: [UInt8(bytes.count)]
        ), chunk[2] != 0xFF, chunk.count >= 5 else { break }
        let take = min(chunk.count - 4, total - bytes.count)
        guard take > 0 else { break }
        bytes.append(contentsOf: chunk[4..<(4 + take)])
      }
      let trimmed = String(bytes: bytes, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters.union(.whitespaces))
      return (trimmed?.isEmpty == false) ? trimmed : nil
    }
  }

  /// Native macOS IOKit HID++ 2.0 packet codec & transport for Logitech Bolt, Unifying, Bluetooth, and USB mice.
  final class NativeLogiHIDTransport: LogiHIDTransport, @unchecked Sendable {
    static let logitechVendorID = 0x046D
    static let boltPID = 0xC548
    static let unifyingPIDs: Set<Int> = [0xC52B, 0xC52F, 0xC532, 0xC534]
    static let hidppShortReportID: UInt8 = 0x10
    static let hidppLongReportID: UInt8 = 0x11
    static let swID: UInt8 = 0x0A

    /// Builds a 20-byte HID++ 2.0 long report packet.
    static func buildLongPacket(
      deviceIndex: UInt8, featureIndex: UInt8, functionID: UInt8, params: [UInt8] = []
    ) -> [UInt8] {
      var bytes = [UInt8](repeating: 0, count: 20)
      bytes[0] = hidppLongReportID
      bytes[1] = deviceIndex
      bytes[2] = featureIndex
      bytes[3] = ((functionID & 0x0F) << 4) | (swID & 0x0F)
      for i in 0..<min(16, params.count) {
        bytes[4 + i] = params[i]
      }
      return bytes
    }

    /// Parses DPI value from HID++ 2.0 feature 0x2201 `getSensorDpi` response bytes (big-endian UInt16 at payload[1..2]).
    static func parseCurrentDPI(from response: [UInt8]) -> Int? {
      guard response.count >= 7 else { return nil }
      let dpi = (Int(response[5]) << 8) | Int(response[6])
      return (100...32_000).contains(dpi) ? dpi : nil
    }

    /// Parses DPI range `(min, max, step)` from HID++ 2.0 feature 0x2201 `getSensorDpiList` response bytes.
    static func parseDPIList(from response: [UInt8]) -> (min: Int, max: Int, step: Int)? {
      guard response.count >= 11 else { return nil }
      var values: [Int] = []
      var step: Int?
      var offset = 5
      while offset + 1 < response.count {
        let word = (Int(response[offset]) << 8) | Int(response[offset + 1])
        offset += 2
        if word == 0 { break }
        if word > 0xE000 {
          step = word - 0xE000
        } else {
          values.append(word)
        }
      }
      guard let minDPI = values.min(), let maxDPI = values.max(), minDPI >= 100, maxDPI >= minDPI else { return nil }
      return (minDPI, maxDPI, max(1, step ?? 50))
    }

    /// Parses SmartShift mode and sensitivity from HID++ 2.0 feature 0x2110 / 0x2111 response.
    static func parseSmartShift(from response: [UInt8]) -> (mode: LogiSmartShiftMode, sensitivity: Int)? {
      guard response.count >= 6 else { return nil }
      let wheelMode = response[4]
      let autoDisengage = response[5]
      if wheelMode == 1 {
        return (.freeSpin, autoDisengage == 0xFF ? 25 : Int(max(1, min(100, autoDisengage))))
      }
      if autoDisengage == 0xFF || autoDisengage == 0 {
        return (.ratchet, 25)
      }
      return (.auto, Int(max(1, min(100, autoDisengage))))
    }

    /// Builds payload for feature 0x2201 `setSensorDpi(sensorIdx=0, dpi)`.
    static func encodeSetDPI(_ dpi: Int) -> [UInt8] {
      let clamped = max(200, min(8000, dpi))
      return [0x00, UInt8((clamped >> 8) & 0xFF), UInt8(clamped & 0xFF)]
    }

    /// Builds payload for feature 0x2110 / 0x2111 `setRatchetControlMode`.
    static func encodeSmartShift(mode: LogiSmartShiftMode, sensitivity: Int) -> [UInt8] {
      let wheelMode: UInt8 = mode == .freeSpin ? 1 : 2
      let autoDisengage: UInt8 = mode == .auto ? UInt8(max(1, min(100, sensitivity))) : 0xFF
      return [wheelMode, autoDisengage, autoDisengage]
    }

    /// Builds payload for feature 0x1814 Change Host `setCurrentHost(zeroBasedHostIndex)`.
    static func encodeChangeHost(channelOneBased: Int) -> [UInt8] {
      [UInt8(max(0, min(2, channelOneBased - 1)))]
    }

    func checkPermission() -> Bool {
      let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
      return access == kIOHIDAccessTypeGranted
    }

    private func openManager() throws -> (IOHIDManager, Set<IOHIDDevice>) {
      let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
      let matching: [String: Any] = [kIOHIDVendorIDKey as String: Self.logitechVendorID]
      IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
      let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
      if openResult == kIOReturnNotPermitted {
        throw LogiHIDError.permissionDenied
      }
      let rawDevices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
      return (manager, rawDevices)
    }

    private static func connectionKind(pid: Int, transport: String) -> LogiConnectionKind {
      if pid == boltPID { return .bolt }
      if unifyingPIDs.contains(pid) { return .unifying }
      if transport.localizedCaseInsensitiveContains("bluetooth") { return .bluetooth }
      return .usb
    }

    private static func deviceID(pid: Int, location: Int, serial: String, conn: LogiConnectionKind, slot: UInt8) -> String {
      "\(String(format: "%04x", pid))-\(location)-\(serial)-\(conn.rawValue)-s\(slot)"
    }

    private static let ioQueue = DispatchQueue(label: "qiqiao.logi.hidpp", qos: .userInitiated)

    private func runOnIOQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
      try await withCheckedThrowingContinuation { continuation in
        Self.ioQueue.async {
          do {
            continuation.resume(returning: try work())
          } catch {
            continuation.resume(throwing: error)
          }
        }
      }
    }

    func discoverDevices() async throws -> [LogiDevice] {
      try await runOnIOQueue {
        try self.discoverDevicesSync()
      }
    }

    private func discoverDevicesSync() throws -> [LogiDevice] {
      let (manager, rawDevices) = try openManager()
      defer { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }

      var discovered: [LogiDevice] = []
      var seenIDs = Set<String>()
      var coveredLocations = Set<Int>()

      // Pass 1: Vendor HID++ 2.0 interfaces (UsagePage 0xFF00 / 0xFF43)
      for dev in rawDevices {
        let usagePage = (IOHIDDeviceGetProperty(dev, kIOHIDPrimaryUsagePageKey as CFString) as? Int) ?? 0
        guard usagePage == 0xFF00 || usagePage == 0xFF43 else { continue }
        let pid = (IOHIDDeviceGetProperty(dev, kIOHIDProductIDKey as CFString) as? Int) ?? 0
        let product = (IOHIDDeviceGetProperty(dev, kIOHIDProductKey as CFString) as? String) ?? "Logitech 鼠标"
        let transport = (IOHIDDeviceGetProperty(dev, kIOHIDTransportKey as CFString) as? String) ?? ""
        let location = (IOHIDDeviceGetProperty(dev, kIOHIDLocationIDKey as CFString) as? Int) ?? 0
        let serial = (IOHIDDeviceGetProperty(dev, kIOHIDSerialNumberKey as CFString) as? String) ?? ""
        let conn = Self.connectionKind(pid: pid, transport: transport)
        let candidateSlots: [UInt8] = (conn == .bolt || conn == .unifying) ? [1, 2, 3, 4, 5, 6] : [0xFF, 1]

        let session = LogiHIDPPSession(device: dev)
        for slot in candidateSlots {
          let boltPaired = (conn == .bolt) ? session.readBoltPairedDevice(slot: slot) : nil
          // On a Bolt receiver, an unpaired slot cannot have an active HID++ device; skip immediately.
          if conn == .bolt && boltPaired == nil { continue }
          let isAwake = session.ping(deviceIndex: slot, attempts: boltPaired != nil ? 4 : 2)
          guard isAwake || boltPaired != nil else { continue }
          let effectiveSerial = boltPaired?.serialHex ?? serial
          let uniqueID = Self.deviceID(pid: pid, location: location, serial: effectiveSerial, conn: conn, slot: slot)
          guard seenIDs.insert(uniqueID).inserted else { continue }
          coveredLocations.insert(location)

          if !isAwake, let paired = boltPaired {
            discovered.append(LogiDevice(
              id: uniqueID,
              modelName: paired.name,
              connection: conn,
              slotIndex: slot,
              vendorID: Self.logitechVendorID,
              productID: paired.wpid != 0 ? paired.wpid : pid,
              supportedHIDPP: true,
              awake: false,
              batteryPercent: nil,
              charging: false,
              isCurrent: discovered.isEmpty,
              capabilities: [.root, .deviceName, .adjustableDPI, .smartShift, .changeHost, .hostsInfo],
              hardware: LogiHardwareSnapshot(),
              hostChannels: []
            ))
            continue
          }

          var features: [LogiHIDFeature: UInt8] = [.root: 0]
          for feat: LogiHIDFeature in [
            .featureSet, .deviceName, .unifiedBattery, .batteryStatus,
            .adjustableDPI, .smartShiftEnhanced, .smartShift, .hiResWheel, .changeHost, .hostsInfo, .reprogControlsV4,
          ] {
            if let idx = session.featureIndex(for: feat, deviceIndex: slot) {
              features[feat] = idx
            }
          }

          let modelName = features[.deviceName].flatMap { session.readDeviceName(deviceIndex: slot, featureIdx: $0) } ?? product

          var batteryPercent: Int?
          var charging = false
          if let batIdx = features[.unifiedBattery],
            let resp = session.request(deviceIndex: slot, featureIndex: batIdx, functionID: 0x01),
            resp[2] != 0xFF, resp.count >= 7
          {
            batteryPercent = Int(resp[4])
            charging = resp[6] == 1 || resp[6] == 2
          } else if let batIdx = features[.batteryStatus],
            let resp = session.request(deviceIndex: slot, featureIndex: batIdx, functionID: 0x00),
            resp[2] != 0xFF, resp.count >= 7
          {
            batteryPercent = Int(resp[4])
            charging = resp[6] == 1 || resp[6] == 2
          }

          var snapshot = LogiHardwareSnapshot()
          if let dpiIdx = features[.adjustableDPI] {
            if let listResp = session.request(deviceIndex: slot, featureIndex: dpiIdx, functionID: 0x01, params: [0x00]),
              let range = Self.parseDPIList(from: listResp)
            {
              snapshot.dpiMin = range.min
              snapshot.dpiMax = range.max
              snapshot.dpiStep = range.step
            }
            if let curResp = session.request(deviceIndex: slot, featureIndex: dpiIdx, functionID: 0x02, params: [0x00]),
              let cur = Self.parseCurrentDPI(from: curResp)
            {
              snapshot.dpi = cur
            }
          }

          if let ssIdx = features[.smartShiftEnhanced],
            let ssResp = session.request(deviceIndex: slot, featureIndex: ssIdx, functionID: 0x01),
            let parsed = Self.parseSmartShift(from: ssResp)
          {
            snapshot.smartShiftMode = parsed.mode
            snapshot.smartShiftSensitivity = parsed.sensitivity
          } else if let ssIdx = features[.smartShift],
            let ssResp = session.request(deviceIndex: slot, featureIndex: ssIdx, functionID: 0x00),
            let parsed = Self.parseSmartShift(from: ssResp)
          {
            snapshot.smartShiftMode = parsed.mode
            snapshot.smartShiftSensitivity = parsed.sensitivity
          }

          if let hrIdx = features[.hiResWheel],
            let hrResp = session.request(deviceIndex: slot, featureIndex: hrIdx, functionID: 0x01),
            hrResp[2] != 0xFF, hrResp.count >= 5
          {
            snapshot.hiResWheel = (hrResp[4] & 0x02) != 0
            snapshot.wheelInvertHardware = (hrResp[4] & 0x04) != 0
          }

          var channels: [LogiHostChannel] = []
          if let hiIdx = features[.hostsInfo],
            let infoResp = session.request(deviceIndex: slot, featureIndex: hiIdx, functionID: 0x00),
            infoResp[2] != 0xFF, infoResp.count >= 8
          {
            let numHosts = min(3, Int(infoResp[6]))
            let currentHost = Int(infoResp[7])
            for h in 0..<numHosts {
              guard let desc = session.request(deviceIndex: slot, featureIndex: hiIdx, functionID: 0x01, params: [UInt8(h)]),
                desc[2] != 0xFF, desc.count >= 10
              else { continue }
              let paired = desc[5] == 1
              let nameLen = Int(desc[8])
              var friendly = ""
              if paired && nameLen > 0 && nameLen <= 48 {
                var nb: [UInt8] = []
                while nb.count < nameLen {
                  guard let chunk = session.request(
                    deviceIndex: slot, featureIndex: hiIdx, functionID: 0x03,
                    params: [UInt8(h), UInt8(nb.count)]
                  ), chunk[2] != 0xFF, chunk.count >= 7 else { break }
                  let take = min(chunk.count - 6, nameLen - nb.count)
                  guard take > 0 else { break }
                  nb.append(contentsOf: chunk[6..<(6 + take)])
                }
                friendly = (String(bytes: nb, encoding: .utf8) ?? "")
                  .trimmingCharacters(in: .controlCharacters.union(.whitespaces))
              }
              let label = friendly.isEmpty ? "通道 \(h + 1)" : "通道 \(h + 1) · \(friendly)"
              channels.append(LogiHostChannel(index: h + 1, name: label, paired: paired, current: h == currentHost))
            }
          } else if let chIdx = features[.changeHost],
            let infoResp = session.request(deviceIndex: slot, featureIndex: chIdx, functionID: 0x00),
            infoResp[2] != 0xFF, infoResp.count >= 6
          {
            let numHosts = min(3, Int(infoResp[4]))
            let currentHost = Int(infoResp[5])
            for h in 0..<numHosts {
              channels.append(LogiHostChannel(index: h + 1, name: "通道 \(h + 1)", paired: true, current: h == currentHost))
            }
          }

          discovered.append(LogiDevice(
            id: uniqueID,
            modelName: modelName,
            connection: conn,
            slotIndex: slot,
            vendorID: Self.logitechVendorID,
            productID: pid,
            supportedHIDPP: true,
            awake: true,
            batteryPercent: batteryPercent,
            charging: charging,
            isCurrent: discovered.isEmpty,
            capabilities: Set(features.keys),
            hardware: snapshot,
            hostChannels: channels
          ))
        }
      }

      // Pass 2: Generic Logitech mouse interfaces without active HID++ device
      for dev in rawDevices {
        let usagePage = (IOHIDDeviceGetProperty(dev, kIOHIDPrimaryUsagePageKey as CFString) as? Int) ?? 0
        let usage = (IOHIDDeviceGetProperty(dev, kIOHIDPrimaryUsageKey as CFString) as? Int) ?? 0
        guard usagePage == kHIDPage_GenericDesktop && usage == kHIDUsage_GD_Mouse else { continue }
        let location = (IOHIDDeviceGetProperty(dev, kIOHIDLocationIDKey as CFString) as? Int) ?? 0
        guard !coveredLocations.contains(location) else { continue }
        let pid = (IOHIDDeviceGetProperty(dev, kIOHIDProductIDKey as CFString) as? Int) ?? 0
        let product = (IOHIDDeviceGetProperty(dev, kIOHIDProductKey as CFString) as? String) ?? "Logitech 鼠标"
        let transport = (IOHIDDeviceGetProperty(dev, kIOHIDTransportKey as CFString) as? String) ?? ""
        let serial = (IOHIDDeviceGetProperty(dev, kIOHIDSerialNumberKey as CFString) as? String) ?? ""
        let conn = Self.connectionKind(pid: pid, transport: transport)
        let uniqueID = Self.deviceID(pid: pid, location: location, serial: serial, conn: conn, slot: 0)
        guard seenIDs.insert(uniqueID).inserted else { continue }
        discovered.append(LogiDevice(
          id: uniqueID,
          modelName: product,
          connection: conn,
          slotIndex: nil,
          vendorID: Self.logitechVendorID,
          productID: pid,
          supportedHIDPP: false,
          awake: true,
          batteryPercent: nil,
          charging: false,
          isCurrent: discovered.isEmpty,
          capabilities: [],
          hardware: LogiHardwareSnapshot(),
          hostChannels: []
        ))
      }

      return discovered.sorted { $0.id < $1.id }
    }

    private func withMatchedSession<T>(
      for target: LogiDevice,
      operation: (LogiHIDPPSession, UInt8) throws -> T
    ) throws -> T {
      guard let slot = target.slotIndex else { throw LogiHIDError.unsupportedFeature }
      let (manager, rawDevices) = try openManager()
      defer { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }

      for dev in rawDevices {
        let usagePage = (IOHIDDeviceGetProperty(dev, kIOHIDPrimaryUsagePageKey as CFString) as? Int) ?? 0
        guard usagePage == 0xFF00 || usagePage == 0xFF43 else { continue }
        let pid = (IOHIDDeviceGetProperty(dev, kIOHIDProductIDKey as CFString) as? Int) ?? 0
        let transport = (IOHIDDeviceGetProperty(dev, kIOHIDTransportKey as CFString) as? String) ?? ""
        let location = (IOHIDDeviceGetProperty(dev, kIOHIDLocationIDKey as CFString) as? Int) ?? 0
        let serial = (IOHIDDeviceGetProperty(dev, kIOHIDSerialNumberKey as CFString) as? String) ?? ""
        let conn = Self.connectionKind(pid: pid, transport: transport)
        let session = LogiHIDPPSession(device: dev)
        let boltSerial = (conn == .bolt) ? session.readBoltPairedDevice(slot: slot)?.serialHex : nil
        let effectiveSerial = boltSerial ?? serial
        let candidateID = Self.deviceID(pid: pid, location: location, serial: effectiveSerial, conn: conn, slot: slot)
        guard candidateID == target.id else { continue }
        guard session.ping(deviceIndex: slot) else { throw LogiHIDError.deviceAsleep }
        if let nameIdx = session.featureIndex(for: .deviceName, deviceIndex: slot),
          let liveName = session.readDeviceName(deviceIndex: slot, featureIdx: nameIdx),
          liveName != target.modelName
        {
          throw LogiHIDError.deviceIdentityChanged
        }
        return try operation(session, slot)
      }
      throw LogiHIDError.deviceDisconnected
    }

    func writeDPI(_ dpi: Int, to device: LogiDevice) async throws -> Int {
      guard device.supportedHIDPP, device.capabilities.contains(.adjustableDPI) else {
        throw LogiHIDError.unsupportedFeature
      }
      guard checkPermission() else { throw LogiHIDError.permissionDenied }
      guard device.awake else { throw LogiHIDError.deviceAsleep }
      return try await runOnIOQueue {
        try self.withMatchedSession(for: device) { session, slot in
          guard let dpiIdx = session.featureIndex(for: .adjustableDPI, deviceIndex: slot) else {
            throw LogiHIDError.unsupportedFeature
          }
          let clamped = max(device.hardware.dpiMin, min(device.hardware.dpiMax, dpi))
          guard let writeResp = session.request(
            deviceIndex: slot, featureIndex: dpiIdx, functionID: 0x03,
            params: Self.encodeSetDPI(clamped)
          ), writeResp[2] != 0xFF else {
            throw LogiHIDError.transportFailure("写入 DPI 未收到有效应答")
          }
          guard let readResp = session.request(
            deviceIndex: slot, featureIndex: dpiIdx, functionID: 0x02, params: [0x00]
          ), let actual = Self.parseCurrentDPI(from: readResp) else {
            throw LogiHIDError.transportFailure("写入 DPI 后回读失败")
          }
          return actual
        }
      }
    }

    func writeSmartShift(mode: LogiSmartShiftMode, sensitivity: Int, to device: LogiDevice) async throws -> (LogiSmartShiftMode, Int) {
      guard device.supportedHIDPP,
        device.capabilities.contains(.smartShiftEnhanced) || device.capabilities.contains(.smartShift)
      else { throw LogiHIDError.unsupportedFeature }
      guard checkPermission() else { throw LogiHIDError.permissionDenied }
      guard device.awake else { throw LogiHIDError.deviceAsleep }
      return try await runOnIOQueue {
        try self.withMatchedSession(for: device) { session, slot in
          let isEnhanced: Bool
          let ssIdx: UInt8
          if let enh = session.featureIndex(for: .smartShiftEnhanced, deviceIndex: slot) {
            ssIdx = enh
            isEnhanced = true
          } else if let basic = session.featureIndex(for: .smartShift, deviceIndex: slot) {
            ssIdx = basic
            isEnhanced = false
          } else {
            throw LogiHIDError.unsupportedFeature
          }
          let setFn: UInt8 = isEnhanced ? 0x02 : 0x01
          let getFn: UInt8 = isEnhanced ? 0x01 : 0x00
          let payload = Self.encodeSmartShift(mode: mode, sensitivity: sensitivity)
          guard let writeResp = session.request(deviceIndex: slot, featureIndex: ssIdx, functionID: setFn, params: payload),
            writeResp[2] != 0xFF
          else {
            throw LogiHIDError.transportFailure("写入 SmartShift 未收到有效应答")
          }
          guard let readResp = session.request(deviceIndex: slot, featureIndex: ssIdx, functionID: getFn),
            let actual = Self.parseSmartShift(from: readResp)
          else {
            throw LogiHIDError.transportFailure("写入 SmartShift 后回读失败")
          }
          return actual
        }
      }
    }

    func switchHost(channel: Int, on device: LogiDevice) async throws {
      guard device.supportedHIDPP, device.capabilities.contains(.changeHost) else {
        throw LogiHIDError.unsupportedFeature
      }
      guard checkPermission() else { throw LogiHIDError.permissionDenied }
      guard device.awake else { throw LogiHIDError.deviceAsleep }
      guard device.hostChannels.contains(where: { $0.index == channel && $0.paired }) else {
        throw LogiHIDError.unsupportedFeature
      }
      try await runOnIOQueue {
        try self.withMatchedSession(for: device) { session, slot in
          guard let chIdx = session.featureIndex(for: .changeHost, deviceIndex: slot) else {
            throw LogiHIDError.unsupportedFeature
          }
          // Switching hosts immediately disconnects the mouse from this receiver channel, so no reply is expected.
          let sent = session.sendWithoutReply(
            deviceIndex: slot, featureIndex: chIdx, functionID: 0x01,
            params: Self.encodeChangeHost(channelOneBased: channel)
          )
          if !sent {
            throw LogiHIDError.transportFailure("发送 Easy-Switch 通道切换指令失败")
          }
        }
      }
    }

    /// Resets any stale `0x2121` HiResWheel / divert state (e.g. left behind in mouse RAM
    /// after another scroll utility like Mos exits) back to standard mode `0x00` so Qiqiao's
    /// smooth scrolling and axis reversal work reliably.
    static func resetStaleHiResWheelIfNeeded() async {
      guard IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted else { return }
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        ioQueue.async {
          defer { continuation.resume() }
          let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
          let matching: [String: Any] = [
            kIOHIDVendorIDKey as String: Self.logitechVendorID,
            kIOHIDPrimaryUsagePageKey as String: 0xFF00,
          ]
          IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
          guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return }
          defer { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }
          guard let rawDevices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else { return }
          for dev in rawDevices {
            let pid = (IOHIDDeviceGetProperty(dev, kIOHIDProductIDKey as CFString) as? Int) ?? 0
            let transport = (IOHIDDeviceGetProperty(dev, kIOHIDTransportKey as CFString) as? String) ?? ""
            let conn = Self.connectionKind(pid: pid, transport: transport)
            let slots: [UInt8] = (conn == .bolt || conn == .unifying) ? [1, 2, 3, 4, 5, 6] : [0xFF, 1]
            let session = LogiHIDPPSession(device: dev)
            for slot in slots {
              if conn == .bolt && session.readBoltPairedDevice(slot: slot) == nil { continue }
              guard session.ping(deviceIndex: slot, attempts: 2),
                let hrIdx = session.featureIndex(for: .hiResWheel, deviceIndex: slot),
                let cur = session.request(deviceIndex: slot, featureIndex: hrIdx, functionID: 0x01),
                cur[2] != 0xFF, cur.count >= 5, cur[4] != 0x00
              else { continue }
              // Function 0x02 = setWheelMode(target=0, resolution=0, invert=0)
              _ = session.request(deviceIndex: slot, featureIndex: hrIdx, functionID: 0x02, params: [0x00])
            }
          }
        }
      }
    }
  }

  /// Coordinator backing「鼠标增强 → 我的鼠标」.
  /// Enforces baseline snapshots, readback verification, conflict yielding, and device identity safety.
  @MainActor @Observable final class MyMouseController {
    private let transport: any LogiHIDTransport
    private let conflictProvider: @MainActor () -> String?

    private(set) var devices: [LogiDevice] = []
    var selectedID: String?
    private(set) var baselines: [String: LogiHardwareSnapshot] = [:]
    private(set) var busy = false
    private(set) var needsPermission = false
    private(set) var conflictApp: String?
    private(set) var statusMessage = ""
    private(set) var lastDisconnectedForHostSwitch: String?

    var selectedDevice: LogiDevice? {
      if let selectedID, let found = devices.first(where: { $0.id == selectedID }) {
        return found
      }
      return devices.first
    }

    func canRestoreBaseline(for deviceID: String) -> Bool {
      guard let base = baselines[deviceID],
        let current = devices.first(where: { $0.id == deviceID })
      else { return false }
      return base != current.hardware
    }

    init(
      transport: any LogiHIDTransport = NativeLogiHIDTransport(),
      conflictProvider: @escaping @MainActor () -> String? = LogiConflictDetector.liveConflict
    ) {
      self.transport = transport
      self.conflictProvider = conflictProvider
    }

    func refresh() async {
      guard !busy else { return }
      busy = true
      defer { busy = false }
      conflictApp = conflictProvider()
      needsPermission = !transport.checkPermission()
      do {
        let found = try await transport.discoverDevices()
        let previousSelected = selectedID
        devices = found
        // Capture initial hardware baseline once per distinct device identity
        for dev in found where dev.supportedHIDPP && baselines[dev.id] == nil {
          baselines[dev.id] = dev.hardware
        }
        if let previousSelected, found.contains(where: { $0.id == previousSelected }) {
          selectedID = previousSelected
        } else {
          selectedID = found.first?.id
        }
        if let switchedID = lastDisconnectedForHostSwitch, found.contains(where: { $0.id == switchedID }) {
          lastDisconnectedForHostSwitch = nil
          statusMessage = "鼠标已回到本机并重新识别"
        } else if found.isEmpty {
          statusMessage = needsPermission
            ? "需要输入监控权限才能自动发现罗技鼠标"
            : "未发现支持直控的罗技鼠标，通用滚轮与按键映射仍可使用"
        } else if let conflict = conflictApp {
          statusMessage = "已识别 \(found.count) 台设备；检测到「\(conflict)」运行中，写入已暂停以避免争抢"
        } else {
          statusMessage = "已识别 \(found.count) 台设备"
        }
      } catch let err as LogiHIDError {
        if err == .permissionDenied { needsPermission = true }
        statusMessage = err.localizedDescription
      } catch {
        statusMessage = "设备刷新失败，请重试"
      }
    }

    private func ensureSafeWrite(for expectedID: String) throws -> (Int, LogiDevice) {
      if let conflict = conflictProvider() {
        conflictApp = conflict
        throw LogiHIDError.conflictSoftware(conflict)
      }
      conflictApp = nil
      guard let idx = devices.firstIndex(where: { $0.id == expectedID }) else {
        throw LogiHIDError.deviceIdentityChanged
      }
      let dev = devices[idx]
      guard dev.awake else { throw LogiHIDError.deviceAsleep }
      return (idx, dev)
    }

    func applyDPI(_ dpi: Int, to deviceID: String) async -> Bool {
      guard !busy else { return false }
      busy = true
      defer { busy = false }
      do {
        let (idx, dev) = try ensureSafeWrite(for: deviceID)
        if baselines[dev.id] == nil { baselines[dev.id] = dev.hardware }
        let readback = try await transport.writeDPI(dpi, to: dev)
        guard devices.indices.contains(idx), devices[idx].id == deviceID else {
          throw LogiHIDError.deviceIdentityChanged
        }
        devices[idx].hardware.dpi = readback
        if readback != dpi {
          statusMessage = LogiHIDError.readbackMismatch(expected: "\(dpi) DPI", actual: "\(readback) DPI").localizedDescription
          return false
        }
        statusMessage = "已写入并回读确认：\(readback) DPI（保存在鼠标硬件中）"
        return true
      } catch let err as LogiHIDError {
        if err == .permissionDenied { needsPermission = true }
        statusMessage = err.localizedDescription
        return false
      } catch {
        statusMessage = "DPI 调节失败，已保留当前硬件实值"
        return false
      }
    }

    func applySmartShift(mode: LogiSmartShiftMode, sensitivity: Int, to deviceID: String) async -> Bool {
      guard !busy else { return false }
      busy = true
      defer { busy = false }
      do {
        let (idx, dev) = try ensureSafeWrite(for: deviceID)
        if baselines[dev.id] == nil { baselines[dev.id] = dev.hardware }
        let (actualMode, actualSens) = try await transport.writeSmartShift(mode: mode, sensitivity: sensitivity, to: dev)
        guard devices.indices.contains(idx), devices[idx].id == deviceID else {
          throw LogiHIDError.deviceIdentityChanged
        }
        devices[idx].hardware.smartShiftMode = actualMode
        devices[idx].hardware.smartShiftSensitivity = actualSens
        if actualMode != mode || (mode == .auto && actualSens != sensitivity) {
          statusMessage = LogiHIDError.readbackMismatch(
            expected: "\(mode.rawValue) \(sensitivity)",
            actual: "\(actualMode.rawValue) \(actualSens)"
          ).localizedDescription
          return false
        }
        statusMessage = "已写入并回读确认：\(actualMode.rawValue)（灵敏度 \(actualSens)）"
        return true
      } catch let err as LogiHIDError {
        if err == .permissionDenied { needsPermission = true }
        statusMessage = err.localizedDescription
        return false
      } catch {
        statusMessage = "SmartShift 调节失败，已保留当前硬件实值"
        return false
      }
    }

    func restoreBaseline(for deviceID: String) async -> Bool {
      guard let base = baselines[deviceID] else { return false }
      var allOK = true
      if let baseDPI = base.dpi {
        allOK = await applyDPI(baseDPI, to: deviceID) && allOK
      }
      if let baseMode = base.smartShiftMode {
        let sens = base.smartShiftSensitivity ?? 50
        allOK = await applySmartShift(mode: baseMode, sensitivity: sens, to: deviceID) && allOK
      }
      if allOK {
        statusMessage = "已恢复至调节前的硬件设置"
      }
      return allOK
    }

    func switchHost(toChannel channel: Int, on deviceID: String) async -> Bool {
      guard !busy else { return false }
      busy = true
      defer { busy = false }
      do {
        let (_, dev) = try ensureSafeWrite(for: deviceID)
        guard let target = dev.hostChannels.first(where: { $0.index == channel && $0.paired }),
          !target.current
        else {
          statusMessage = "请选择其他已配对的主机通道"
          return false
        }
        try await transport.switchHost(channel: channel, on: dev)
        lastDisconnectedForHostSwitch = deviceID
        statusMessage = "已发送切换到通道 \(channel) 指令。如需返回本机，请按鼠标底部 Easy-Switch 按钮切回原通道。"
        return true
      } catch let err as LogiHIDError {
        if err == .permissionDenied { needsPermission = true }
        statusMessage = err.localizedDescription
        return false
      } catch {
        statusMessage = "切换主机失败，原连接保持不变"
        return false
      }
    }
  }
#endif
