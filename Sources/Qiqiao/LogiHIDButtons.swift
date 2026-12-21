#if !QIQIAO_STORE
  import AppKit
  import Carbon
  import CoreGraphics
  import Foundation
  import IOKit.hid
  import Observation

  /// Physical customizable button & wheel slots on Logitech MX Master series mice.
  enum LogiButtonSlot: String, CaseIterable, Codable, Identifiable, Sendable {
    case middle
    case modeShift
    case thumbWheel
    case forward
    case back
    case gesture, haptic, tiltLeft, tiltRight

    var id: String { rawValue }

    var title: String {
      switch self {
      case .middle: "中键单击"
      case .modeShift: "灵敏度 / 模式切换"
      case .thumbWheel: "拇指滚轮"
      case .forward: "前进（侧键 5）"
      case .back: "后退（侧键 4）"
      case .gesture: "手势按钮"
      case .haptic: "触觉面板"
      case .tiltLeft: "滚轮左倾"
      case .tiltRight: "滚轮右倾"
      }
    }

    var shortLabel: String {
      switch self {
      case .middle: "中键单击"
      case .modeShift: "模式切换"
      case .thumbWheel: "拇指滚轮"
      case .forward: "前进"
      case .back: "后退"
      case .gesture: "手势按钮"
      case .haptic: "触觉面板"
      case .tiltLeft: "滚轮左倾"
      case .tiltRight: "滚轮右倾"
      }
    }

    var systemImage: String {
      switch self {
      case .middle: "computermouse"
      case .modeShift: "dial.medium"
      case .thumbWheel: "arrow.left.and.right"
      case .forward: "arrow.right.circle"
      case .back: "arrow.left.circle"
      case .gesture, .haptic: "hand.tap"
      case .tiltLeft: "arrow.left"
      case .tiltRight: "arrow.right"
      }
    }

    /// HID++ 2.0 `0x1B04` Control ID (CID) on MX Master 3 / 3S.
    var cid: UInt16 {
      switch self {
      case .middle: 0x0052
      case .modeShift: 0x00C4
      case .thumbWheel: 0x00D7
      case .forward: 0x0056
      case .back: 0x0053
      case .gesture: 0x00C3
      case .haptic: 0x01A0
      case .tiltLeft: 0x005B
      case .tiltRight: 0x005D
      }
    }

    /// Standard macOS `CGEvent` mouse button number when delivered through macOS HID pointer events.
    /// `nil` for Logitech HID++-only controls (`gesture` 0x00C3, `modeShift` 0x00C4) that require `0x1B04` divert.
    var standardButtonNumber: Int? {
      switch self {
      case .middle: 2
      case .back: 3
      case .forward: 4
      case .modeShift, .gesture, .thumbWheel, .haptic, .tiltLeft, .tiltRight: nil
      }
    }

    var requiresHIDPPDivert: Bool {
      standardButtonNumber == nil && !isWheelSlot
    }

    var isWheelSlot: Bool {
      self == .thumbWheel
    }

    var defaultSummary: String {
      switch self {
      case .middle: "中键单击"
      case .modeShift: "切换棘轮 / 无极"
      case .thumbWheel: "水平滚动"
      case .forward: "前进（侧键 5）"
      case .back: "后退（侧键 4）"
      case .gesture, .haptic, .tiltLeft, .tiltRight: "系统默认"
      }
    }

    static func from(cid: UInt16) -> LogiButtonSlot? {
      allCases.first { $0.cid == cid }
    }
  }

  /// User-facing action assignable to any Logitech button slot.
  enum LogiButtonAction: String, CaseIterable, Codable, Identifiable, Sendable {
    case systemDefault
    case closeTab
    case newTab
    case back
    case forward
    case copy
    case paste
    case missionControl
    case cycleDPI
    case toggleSmartShift
    case qiqiaoClipboard
    case qiqiaoCapture
    case disabled

    var id: String { rawValue }

    var title: String {
      switch self {
      case .systemDefault: "系统默认"
      case .closeTab: "关闭标签页"
      case .newTab: "新建标签页"
      case .back: "后退"
      case .forward: "前进"
      case .copy: "复制"
      case .paste: "粘贴"
      case .missionControl: "调度中心"
      case .cycleDPI: "循环灵敏度预设"
      case .toggleSmartShift: "切换棘轮 / 无极"
      case .qiqiaoClipboard: "七巧 · 剪贴板历史"
      case .qiqiaoCapture: "七巧 · 区域截图"
      case .disabled: "禁用此键"
      }
    }

    var detailBadge: String? {
      switch self {
      case .closeTab: "⌘W"
      case .newTab: "⌘T"
      case .back: "⌘["
      case .forward: "⌘]"
      case .copy: "⌘C"
      case .paste: "⌘V"
      case .missionControl: "⌃↑"
      case .cycleDPI: "DPI"
      case .toggleSmartShift: "滚轮"
      case .qiqiaoClipboard: "七巧"
      case .qiqiaoCapture: "七巧"
      case .systemDefault, .disabled: nil
      }
    }

    var icon: String {
      switch self {
      case .systemDefault: "circle.dotted"
      case .closeTab: "xmark.square"
      case .newTab: "plus.square"
      case .back: "arrow.left.circle"
      case .forward: "arrow.right.circle"
      case .copy: "doc.on.doc"
      case .paste: "doc.on.clipboard"
      case .missionControl: "rectangle.3.group"
      case .cycleDPI: "gauge.with.dots.needle.67percent"
      case .toggleSmartShift: "arrow.up.arrow.down.circle"
      case .qiqiaoClipboard: "clipboard"
      case .qiqiaoCapture: "viewfinder"
      case .disabled: "nosign"
      }
    }

    /// Actions available for standard pointer buttons (middle / back / forward) vs HID++-only buttons.
    static func options(for slot: LogiButtonSlot) -> [LogiButtonAction] {
      if slot.requiresHIDPPDivert {
        return allCases
      }
      // Standard buttons route through Qiqiao's `MouseButtons` (`MouseBinding`).
      return [.systemDefault, .closeTab, .newTab, .back, .forward, .copy, .paste, .missionControl]
    }

    var shortcut: MouseShortcut? {
      switch self {
      case .closeTab: MouseShortcut(code: 13, modifiers: CGEventFlags.maskCommand.rawValue)
      case .newTab: MouseShortcut(code: 17, modifiers: CGEventFlags.maskCommand.rawValue)
      case .back: MouseShortcut(code: 33, modifiers: CGEventFlags.maskCommand.rawValue)
      case .forward: MouseShortcut(code: 30, modifiers: CGEventFlags.maskCommand.rawValue)
      case .copy: MouseShortcut(code: 8, modifiers: CGEventFlags.maskCommand.rawValue)
      case .paste: MouseShortcut(code: 9, modifiers: CGEventFlags.maskCommand.rawValue)
      case .missionControl: MouseShortcut(code: 126, modifiers: CGEventFlags.maskControl.rawValue)
      default: nil
      }
    }

    var mouseBinding: MouseBinding? {
      if self == .systemDefault { return nil }
      return shortcut.map { .shortcut($0) }
    }

    static func matching(binding: MouseBinding?) -> LogiButtonAction {
      guard case .shortcut(let sc) = binding else { return .systemDefault }
      return allCases.first { $0.shortcut == sc } ?? .systemDefault
    }
  }

  /// Persisted user configuration for Logitech HID++ buttons & DPI cycle presets.
  struct LogiButtonProfile: Codable, Equatable, Sendable {
    static let storageKey = "logi.buttonProfile.v1"

    var bindings: [String: LogiButtonAction] = [:]
    var gaming: [Int:LogiButtonAction]?
    var dpiPresets: [Int] = [1000, 1500, 2400]

    func action(for slot: LogiButtonSlot) -> LogiButtonAction {
      bindings[slot.rawValue] ?? .systemDefault
    }

    mutating func set(_ action: LogiButtonAction, for slot: LogiButtonSlot) {
      if action == .systemDefault {
        bindings.removeValue(forKey: slot.rawValue)
      } else {
        bindings[slot.rawValue] = action
      }
    }

    var divertedSlots: [LogiButtonSlot] {
      LogiButtonSlot.allCases.filter { $0.requiresHIDPPDivert && action(for: $0) != .systemDefault }
    }

    func nextDPI(after current: Int) -> Int {
      let clean = Array(Set(dpiPresets.filter { (50..<0xE000).contains($0) })).sorted()
      guard !clean.isEmpty else { return current }
      if let next = clean.first(where: { $0 > current }) {
        return next
      }
      return clean[0]
    }

    static func load(from defaults: UserDefaults = .standard) -> LogiButtonProfile {
      guard let data = defaults.data(forKey: storageKey),
        let decoded = try? JSONDecoder().decode(LogiButtonProfile.self, from: data)
      else { return LogiButtonProfile() }
      return decoded
    }

    func save(to defaults: UserDefaults = .standard) {
      if let data = try? JSONEncoder().encode(self) {
        defaults.set(data, forKey: Self.storageKey)
      }
    }
  }

  /// Parses pressed 16-bit big-endian CIDs from a HID++ 2.0 `0x1B04` `divertedButtonsEvent` frame.
  enum LogiReprogParser {
    static func pressedCIDs(from report: [UInt8], expectedFeatureIndex: UInt8) -> Set<UInt16>? {
      guard report.count >= 12,
        report[0] == NativeLogiHIDTransport.hidppLongReportID,
        report[2] == expectedFeatureIndex,
        (report[3] >> 4) == 0 // Event 0x00: divertedButtonsEvent
      else { return nil }
      var cids = Set<UInt16>()
      for i in stride(from: 4, to: 12, by: 2) {
        let cid = (UInt16(report[i]) << 8) | UInt16(report[i + 1])
        if cid != 0 { cids.insert(cid) }
      }
      return cids
    }

    /// Builds `0x1B04` `fn 0x03` (`setCidReporting`) payload for diverting or undiverting a CID.
    static func encodeSetCidReporting(cid: UInt16, divert: Bool) -> [UInt8] {
      // byte[0..1] = CID (BE), byte[2] = flags (bit 0 = divert, bit 1 = dvalid)
      let flags: UInt8 = divert ? 0x03 : 0x02
      return [UInt8((cid >> 8) & 0xFF), UInt8(cid & 0xFF), flags, 0x00, 0x00]
    }

    static func isDiverted(_ report: [UInt8]?, cid: UInt16) -> Bool? {
      guard let report, report.count >= 7,
        report[0] == NativeLogiHIDTransport.hidppLongReportID, report[3] >> 4 == 2,
        UInt16(report[4]) << 8 | UInt16(report[5]) == cid else { return nil }
      return report[6] & 0x01 != 0
    }
  }

  /// A missing radio reply is not a disconnect. Keep receiving button reports even
  /// when the mouse sleeps; only a confirmed loss warrants another SET.
  struct LogiReportingMonitor {
    private var nextProbe = ContinuousClock.now + .seconds(20)

    mutating func activity(at now: ContinuousClock.Instant, reconnect: Bool = false) {
      nextProbe = now + .seconds(20)
      if reconnect {
        pressed.removeAll()
        lastRepair.removeAll()
      }
    }

    mutating func probeDue(at now: ContinuousClock.Instant) -> Bool {
      guard now >= nextProbe else { return false }
      activity(at: now)
      return true
    }

    private(set) var pressed = Set<UInt16>()
    private var lastRepair = [UInt16: ContinuousClock.Instant]()

    mutating func newPresses(_ ids: Set<UInt16>) -> Set<UInt16> {
      defer { pressed = ids }
      return ids.subtracting(pressed)
    }

    mutating func needsRepair(_ cid: UInt16, diverted: Bool?, now: ContinuousClock.Instant) -> Bool {
      guard diverted == false else { return false }
      if let last = lastRepair[cid], now - last < .seconds(3) { return false }
      lastRepair[cid] = now
      pressed.remove(cid)
      return true
    }
  }

  enum LogiButtonCaptureStatus: Sendable {
    case started(complete: Bool)
    case stopped
  }

  protocol LogiButtonCapture: AnyObject {
    func stop()
    func drain()
    func start(device: LogiDevice, slots: [LogiButtonSlot], gaming: Set<Int>,
      gamePress: @escaping @MainActor @Sendable (Int) -> Void,
      status: @escaping @MainActor @Sendable (LogiButtonCaptureStatus) -> Void,
      onPress: @escaping @MainActor @Sendable (LogiButtonSlot) -> Void)
  }

  /// Serialize release and reacquisition. Never divert a button on the first arbitrary receiver.
  final class LogiHIDButtonInterceptor: LogiButtonCapture, @unchecked Sendable {
    private let queue = DispatchQueue(label: "qiqiao.mouse.controls", qos: .userInitiated)
    private let lock = NSLock()
    private var generation = 0

    func stop() { lock.withLock { generation &+= 1 } }

    func drain() {
      stop()
      let done = DispatchSemaphore(value:0)
      queue.async { done.signal() }
      _ = done.wait(timeout:.now()+3)
    }

    func start(device: LogiDevice, slots: [LogiButtonSlot], gaming:Set<Int>,
      gamePress: @escaping @MainActor @Sendable (Int) -> Void,
      status: @escaping @MainActor @Sendable (LogiButtonCaptureStatus) -> Void,
      onPress: @escaping @MainActor @Sendable (LogiButtonSlot) -> Void
    ) {
      stop()
      let ticket = lock.withLock { generation }
      queue.async { [self] in
        func current() -> Bool { lock.withLock { generation == ticket } }
        guard current() else { return }
        defer { if current() { Task { @MainActor in status(.stopped) } } }
        try? NativeLogiHIDTransport().withMatchedSession(for:device) { session, index in
          if !gaming.isEmpty {
            guard current(), let spy = session.featureIndex(for:.gamingButtons,deviceIndex:index),
              let mode = session.featureIndex(for:.onboardProfiles,deviceIndex:index) else { return }
            let controls = session.gaming(index:index,spy:spy,onboard:mode)
            _ = controls.capture(slots:gaming) {
              var previous: UInt16 = 0
              session.eventHandler = { data in
                guard data.count >= 6, data[0] == 0x11, data[1] == index, data[2] == spy, data[3] == 0,
                      let (mask,pressed) = GamingButtons.newPresses(previous:previous,payload:Array(data[4...5]),slots:gaming)
                else { return }
                previous = mask
                for key in pressed { Task { @MainActor in gamePress(key) } }
              }
              Task { @MainActor in status(.started(complete: true)) }
              while current(), !session.deviceRemoved { CFRunLoopRunInMode(.defaultMode,0.08,false) }
              session.eventHandler = nil
            }
            return
          }
          guard let feature = session.featureIndex(for:.reprogControlsV4, deviceIndex:index) else { return }
          let wireless = session.featureIndex(for: .wirelessDeviceStatus, deviceIndex: index)
          func isDiverted(_ cid: UInt16) -> Bool? {
            let cidBytes = [UInt8(cid >> 8), UInt8(truncatingIfNeeded: cid)]
            // Bolt can batch replies for ~1s in low-power mode. request pumps
            // this same run loop, so gesture notifications still arrive meanwhile.
            let report = session.request(deviceIndex: index, featureIndex: feature, functionID: 2,
              params: cidBytes, timeout: 1.4)
            return LogiReprogParser.isDiverted(report, cid: cid)
          }
          func setDivert(_ cid: UInt16, enabled: Bool) {
            _ = session.request(deviceIndex: index, featureIndex: feature, functionID: 3,
              params: LogiReprogParser.encodeSetCidReporting(cid: cid, divert: enabled), timeout: enabled ? 0.35 : 0.15)
          }
          var owned = [UInt16:LogiButtonSlot]()
          defer {
            session.eventHandler = nil
            for cid in owned.keys { setDivert(cid, enabled: false) }
          }
          for slot in slots {
            guard current(), let cid = slot.control(in:device.hardware.divertable) else { continue }
            setDivert(cid, enabled: true)
            if isDiverted(cid) == true {
              owned[cid] = slot
            } else {
              setDivert(cid, enabled: false)
            }
          }
          guard !owned.isEmpty, current() else { return }
          var monitor = LogiReportingMonitor()
          var recheck = Set<UInt16>()
          session.eventHandler = { bytes in
            guard bytes.count >= 4, bytes[1] == index else { return }
            let reconnect = bytes[2] == wireless && bytes[3] == 0
            monitor.activity(at: .now, reconnect: reconnect)
            if reconnect {
              // A sleeping mouse may reconnect without removing the Bolt receiver.
              recheck.formUnion(owned.keys)
              return
            }
            // A SET echo from another handle is a hint, never proof of the current state.
            if bytes.count >= 7, bytes[1] == index, bytes[2] == feature,
              bytes[3] >> 4 == 3, bytes[6] & 3 == 2 {
              let cid = UInt16(bytes[4]) << 8 | UInt16(bytes[5])
              if owned[cid] != nil { recheck.insert(cid) }
              return
            }
            guard bytes.count >= 12, bytes[1] == index, bytes[3] == 0,
                  let ids = LogiReprogParser.pressedCIDs(from:bytes,expectedFeatureIndex:feature) else { return }
            for id in monitor.newPresses(ids) {
              if let slot = owned[id] { Task { @MainActor in onPress(slot) } }
            }
          }
          let complete = owned.count == slots.count
          Task { @MainActor in status(.started(complete: complete)) }
          let clock = ContinuousClock()
          while current(), !session.deviceRemoved {
            CFRunLoopRunInMode(.defaultMode, 0.08, false)
            if monitor.probeDue(at: clock.now) {
              recheck.formUnion(owned.keys)
            }
            // The receiver can stay connected after the mouse resets temporary reporting settings.
            guard current(), let cid = recheck.popFirst() else { continue }
            let diverted = isDiverted(cid)
            if current(), !session.deviceRemoved, monitor.needsRepair(cid, diverted: diverted, now: clock.now) {
              setDivert(cid, enabled: true)
              recheck.insert(cid)
            }
          }
        }
      }
    }
  }

  /// App-wide coordinator synchronizing Logitech HID++ button bindings, standard `MouseButtons`,
  /// and hardware execution (DPI preset cycling, SmartShift toggle, shortcuts, Qiqiao actions).
  @MainActor @Observable final class LogiButtonCoordinator {
    static let shared = LogiButtonCoordinator()

    var profile: LogiButtonProfile
    private let defaults: UserDefaults
    // Retain the attempt until capture stops, including while the listener is healthy.
    private var activation: Task<Void,Never>?
    private var retry: Task<Void,Never>?
    private var revision = 0
    private let targetKey = "logi.buttons.target.v1"
    private let interceptor: any LogiButtonCapture
    private let transport: any LogiHIDTransport
    private let retryDelay: Duration
    private var nextRetryDelay: Duration
    private var activeQuickAction: ((QuickAction) -> Void)?
    private var activeNotice: ((String) -> Void)?
    private(set) var interceptorActive = false

    init(defaults: UserDefaults = .standard,
      interceptor: any LogiButtonCapture = LogiHIDButtonInterceptor(),
      transport: any LogiHIDTransport = NativeLogiHIDTransport(), retryDelay: Duration = .seconds(3)
    ) {
      self.defaults = defaults
      self.interceptor = interceptor
      self.transport = transport
      self.retryDelay = retryDelay
      self.nextRetryDelay = retryDelay
      self.profile = LogiButtonProfile.load(from: defaults)
    }

    func action(for slot: LogiButtonSlot, buttons: MouseButtons, device:LogiDevice? = nil) -> LogiButtonAction {
      if let stdBtn = slot.standardButtonNumber {
        return LogiButtonAction.matching(binding: buttons.rules.binding(stdBtn, app: nil))
      }
      if let device, let target = defaults.string(forKey:targetKey), target != device.id { return .systemDefault }
      return profile.action(for: slot)
    }

    private func select(_ device:LogiDevice) {
      if let old = defaults.string(forKey:targetKey), old != device.id {
        profile.save(to:defaults)
        defaults.set(defaults.data(forKey:LogiButtonProfile.storageKey),forKey:"logi.saved."+old)
        let saved = defaults.data(forKey:"logi.saved."+device.id)
        profile = saved.flatMap { try? JSONDecoder().decode(LogiButtonProfile.self,from:$0) } ?? LogiButtonProfile()
      }
      defaults.set(device.id,forKey:targetKey)
    }

    func gameAction(_ key:Int, device:LogiDevice) -> LogiButtonAction {
      guard defaults.string(forKey:targetKey) == device.id else { return .systemDefault }
      return profile.gaming?[key] ?? .systemDefault
    }

    func setGameAction(_ action:LogiButtonAction,key:Int,device:LogiDevice) {
      guard device.hardware.gamingSlots.contains(key) else { return }
      select(device)
      var map = profile.gaming ?? [:]
      map[key] = action == .systemDefault ? nil : action
      profile.gaming = map
      profile.save(to:defaults)
      reconcile(restart: true)
    }

    func setAction(
      _ action: LogiButtonAction,
      for slot: LogiButtonSlot,
      buttons: MouseButtons,
      device: LogiDevice? = nil,
      quickAction: ((QuickAction) -> Void)? = nil,
      notice: ((String) -> Void)? = nil
    ) {
      if let quickAction { activeQuickAction = quickAction }
      if let notice { activeNotice = notice }

      if let stdBtn = slot.standardButtonNumber {
        buttons.set(action.mouseBinding, button: stdBtn, app: nil)
        if action != .systemDefault && !buttons.enabled {
          buttons.start()
        }
        return
      }
      if let device { select(device) }
      profile.set(action, for: slot)
      profile.save(to: defaults)
      reconcile(restart: true)
    }

    func updateDPIPresets(_ presets: [Int]) {
      let clean = Array(Set(presets.filter { (50..<0xE000).contains($0) })).sorted()
      guard !clean.isEmpty else { return }
      profile.dpiPresets = clean
      profile.save(to: defaults)
    }

    func bindAppHooks(quickAction: @escaping (QuickAction) -> Void, notice: @escaping (String) -> Void) {
      activeQuickAction = quickAction
      activeNotice = notice
      reconcile()
    }

    func reconcile(restart: Bool = false) {
      let diverted = profile.divertedSlots
      let game = Set((profile.gaming ?? [:]).keys)
      guard !diverted.isEmpty || !game.isEmpty,
        LogiConflictDetector.liveConflict() == nil,
        !InputConflict.mouse.isRunning
      else {
        stop()
        return
      }
      if restart { stop() }
      guard activation == nil, retry == nil, transport.checkPermission() else { return }
      let ticket = revision
      let target = defaults.string(forKey:targetKey)
      activation = Task { [weak self, transport] in
        let all = (try? await transport.discoverDevices()) ?? []
        guard !Task.isCancelled, let self, ticket == revision else { return }
        guard LogiConflictDetector.liveConflict() == nil, !InputConflict.mouse.isRunning else {
          stop()
          return
        }
        let matches = all.filter { device in
          device.awake && (target == nil || device.id == target) &&
            (game.isEmpty ? diverted.contains { $0.control(in:device.hardware.divertable) != nil } : game.isSubset(of:device.hardware.gamingSlots))
        }
        guard matches.count == 1, let device = matches.first else {
          retryCapture()
          return
        }
        interceptor.start(device:device,slots:diverted,gaming:game,gamePress: { [weak self] key in
          guard let self, revision == ticket, activation != nil, let action = profile.gaming?[key] else { return }
          perform(action,deviceID:device.id)
        },status: { [weak self] status in
          guard let self, revision == ticket, activation != nil else { return }
          switch status {
          case .started(let complete):
            nextRetryDelay = retryDelay
            interceptorActive = complete
            if !complete { activeNotice?("部分鼠标按键未能接管，请检查设备和输入监控权限") }
          case .stopped:
            retryCapture()
          }
        }) { [weak self] slot in
          guard let self, revision == ticket, activation != nil else { return }
          perform(profile.action(for:slot), deviceID:device.id)
        }
      }
    }

    private func retryCapture() {
      revision &+= 1
      activation = nil
      interceptorActive = false
      let delay = nextRetryDelay
      nextRetryDelay = min(delay * 2, .seconds(30))
      retry = Task { [weak self] in
        do { try await Task.sleep(for: delay) } catch { return }
        guard !Task.isCancelled, let self else { return }
        retry = nil
        reconcile()
      }
    }

    func stop() {
      revision &+= 1
      activation?.cancel()
      activation = nil
      retry?.cancel()
      retry = nil
      nextRetryDelay = retryDelay
      interceptor.stop()
      interceptorActive = false
    }

    func shutdown() {
      stop()
      interceptor.drain()
    }

    private func perform(_ action:LogiButtonAction, deviceID: String) {
      guard PasteTarget.sessionActive, !IsSecureEventInputEnabled(), LogiConflictDetector.liveConflict() == nil else { return }
      switch action {
      case .systemDefault, .disabled:
        return
      case .qiqiaoClipboard:
        activeQuickAction?(.pasteList)
      case .qiqiaoCapture:
        activeQuickAction?(.area)
      case .cycleDPI:
        Task { await cycleHardwareDPI(deviceID) }
      case .toggleSmartShift:
        Task { await toggleHardwareSmartShift(deviceID) }
      default:
        if let shortcut = action.shortcut {
          Self.postShortcut(shortcut)
        }
      }
    }

    private static func postShortcut(_ shortcut: MouseShortcut) {
      guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else { return }
      let held = CGEventSource.flagsState(.hidSystemState)
      let events = shortcutEvents(shortcut, physicalFlags: held)
      for event in events {
        event.post(tap: shortcut.flags == .maskCommand ? .cghidEventTap : .cgSessionEventTap)
      }
    }

    // A W-up carrying only the Command flag leaves Command down in the session.
    // Construct the entire chord before posting, and release only our own modifier.
    static func shortcutEvents(_ shortcut: MouseShortcut, physicalFlags: CGEventFlags) -> [CGEvent] {
      guard let source = CGEventSource(stateID: .hidSystemState),
        let down = CGEvent(keyboardEventSource: source, virtualKey: shortcut.code, keyDown: true),
        let up = CGEvent(keyboardEventSource: source, virtualKey: shortcut.code, keyDown: false)
      else { return [] }
      down.flags = shortcut.flags
      up.flags = shortcut.flags
      guard shortcut.flags == .maskCommand, !physicalFlags.contains(.maskCommand) else { return [down, up] }
      let command = CGKeyCode(kVK_Command)
      guard let press = CGEvent(keyboardEventSource: source, virtualKey: command, keyDown: true),
        let release = CGEvent(keyboardEventSource: source, virtualKey: command, keyDown: false)
      else { return [] }
      press.flags = .maskCommand
      release.flags = physicalFlags
      return [press, down, up, release]
    }

    private func cycleHardwareDPI(_ deviceID: String) async {
      guard LogiConflictDetector.liveConflict() == nil else { return }
      let transport = NativeLogiHIDTransport()
      guard let devices = try? await transport.discoverDevices(),
        let dev = devices.first(where: { $0.id == deviceID && $0.awake && $0.canSetDPI }),
        let curDPI = dev.hardware.dpi
      else { return }
      let choices = profile.dpiPresets.filter { dev.hardware.dpiLevels.contains($0) }.sorted()
      guard let next = choices.first(where: { $0 > curDPI }) ?? choices.first else {
        activeNotice?("此鼠标不支持当前 DPI 预设，请先添加可用档位")
        return
      }
      if let readback = try? await transport.writeDPI(next, to: dev) {
        activeNotice?("鼠标灵敏度已切换至 \(readback) DPI")
      }
    }

    private func toggleHardwareSmartShift(_ deviceID: String) async {
      guard LogiConflictDetector.liveConflict() == nil else { return }
      let transport = NativeLogiHIDTransport()
      guard let devices = try? await transport.discoverDevices(),
        let dev = devices.first(where: {
          $0.id == deviceID && $0.supportedHIDPP && $0.awake
            && ($0.capabilities.contains(.smartShift) || $0.capabilities.contains(.smartShiftEnhanced))
        })
      else { return }
      let nextMode: LogiSmartShiftMode = dev.hardware.smartShiftMode == .freeSpin ? .ratchet : .freeSpin
      let sens = dev.hardware.smartShiftSensitivity ?? 25
      if let (actual, _) = try? await transport.writeSmartShift(mode: nextMode, sensitivity: sens, to: dev) {
        activeNotice?("滚轮已切换至\(actual.rawValue)")
      }
    }
  }
#endif
