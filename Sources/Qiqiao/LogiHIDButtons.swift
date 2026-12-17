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
    case gesture

    var id: String { rawValue }

    var title: String {
      switch self {
      case .middle: "中键单击"
      case .modeShift: "灵敏度 / 模式切换"
      case .thumbWheel: "拇指滚轮"
      case .forward: "前进（侧键 5）"
      case .back: "后退（侧键 4）"
      case .gesture: "手势按钮"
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
      }
    }

    var systemImage: String {
      switch self {
      case .middle: "computermouse"
      case .modeShift: "dial.medium"
      case .thumbWheel: "arrow.left.and.right"
      case .forward: "arrow.right.circle"
      case .back: "arrow.left.circle"
      case .gesture: "hand.tap"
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
      }
    }

    /// Standard macOS `CGEvent` mouse button number when delivered through macOS HID pointer events.
    /// `nil` for Logitech HID++-only controls (`gesture` 0x00C3, `modeShift` 0x00C4) that require `0x1B04` divert.
    var standardButtonNumber: Int? {
      switch self {
      case .middle: 2
      case .back: 3
      case .forward: 4
      case .modeShift, .gesture, .thumbWheel: nil
      }
    }

    var requiresHIDPPDivert: Bool {
      self == .gesture || self == .modeShift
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
      case .gesture: "系统默认"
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
      let clean = Array(Set(dpiPresets.filter { (200...8000).contains($0) })).sorted()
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
  }

  /// Dedicated background IOKit HID++ `0x1B04` divert listener for MX Master gesture & mode-shift buttons.
  final class LogiHIDButtonInterceptor: @unchecked Sendable {
    private let lock = NSLock()
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var stopping = false
    private var activeDiverted: Set<UInt16> = []

    var isRunning: Bool {
      lock.lock()
      defer { lock.unlock() }
      return thread != nil && !stopping
    }

    func start(divertedSlots: [LogiButtonSlot], onPress: @escaping @MainActor (LogiButtonSlot) -> Void) {
      stop()
      let targetCIDs = Set(divertedSlots.map(\.cid))
      guard !targetCIDs.isEmpty else { return }
      guard IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted else { return }

      lock.lock()
      stopping = false
      activeDiverted = targetCIDs
      let worker = Thread { [weak self] in
        self?.runLoopMain(targetCIDs: targetCIDs, onPress: onPress)
      }
      worker.name = "qiqiao.logi.reprog.listener"
      worker.qualityOfService = .userInteractive
      thread = worker
      lock.unlock()
      worker.start()
    }

    func stop() {
      lock.lock()
      stopping = true
      let rl = runLoop
      let worker = thread
      thread = nil
      runLoop = nil
      lock.unlock()
      if let rl {
        CFRunLoopStop(rl)
      }
      // Wait briefly for clean undivert on worker thread without blocking UI for long
      if let worker, worker != Thread.current {
        let deadline = Date().addingTimeInterval(0.35)
        while worker.isExecuting && Date() < deadline {
          Thread.sleep(forTimeInterval: 0.01)
        }
      }
    }

    private func runLoopMain(targetCIDs: Set<UInt16>, onPress: @escaping @MainActor (LogiButtonSlot) -> Void) {
      guard let currentRL = CFRunLoopGetCurrent() else { return }
      lock.lock()
      if stopping {
        lock.unlock()
        return
      }
      runLoop = currentRL
      lock.unlock()

      let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
      let matching: [String: Any] = [
        kIOHIDVendorIDKey as String: NativeLogiHIDTransport.logitechVendorID,
        kIOHIDPrimaryUsagePageKey as String: 0xFF00,
      ]
      IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
      guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return }
      defer { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }

      guard let rawDevices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>,
        let dev = rawDevices.first
      else { return }

      let reportBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
      reportBuf.initialize(repeating: 0, count: 64)
      defer { reportBuf.deallocate() }

      final class CallbackState {
        var responses: [[UInt8]] = []
        var reprogFeatureIdx: UInt8?
        var targetSlot: UInt8 = 1
        var pressed: Set<UInt16> = []
        var listening = false
        var onPress: (@MainActor (LogiButtonSlot) -> Void)?
      }

      let state = CallbackState()
      state.onPress = onPress
      IOHIDDeviceScheduleWithRunLoop(dev, currentRL, CFRunLoopMode.defaultMode.rawValue)
      let ctx = Unmanaged.passUnretained(state).toOpaque()
      IOHIDDeviceRegisterInputReportCallback(
        dev, reportBuf, 64,
        { context, _, _, _, _, report, length in
          guard let context, length > 0 else { return }
          let st = Unmanaged<CallbackState>.fromOpaque(context).takeUnretainedValue()
          let bytes = Array(UnsafeBufferPointer(start: report, count: length))
          if !st.listening {
            st.responses.append(bytes)
            return
          }
          guard let idx = st.reprogFeatureIdx,
            bytes.count >= 12,
            bytes[1] == st.targetSlot,
            let currentCIDs = LogiReprogParser.pressedCIDs(from: bytes, expectedFeatureIndex: idx)
          else { return }
          let newlyPressed = currentCIDs.subtracting(st.pressed)
          st.pressed = currentCIDs
          for cid in newlyPressed {
            if let slot = LogiButtonSlot.from(cid: cid), let handler = st.onPress {
              Task { @MainActor in handler(slot) }
            }
          }
        },
        ctx
      )
      defer {
        IOHIDDeviceRegisterInputReportCallback(dev, reportBuf, 64, nil, nil)
        IOHIDDeviceUnscheduleFromRunLoop(dev, currentRL, CFRunLoopMode.defaultMode.rawValue)
      }

      func sendSync(devIdx: UInt8, featIdx: UInt8, fn: UInt8, params: [UInt8] = [], timeout: TimeInterval = 0.25) -> [UInt8]? {
        state.responses.removeAll(keepingCapacity: true)
        var pkt = [UInt8](repeating: 0, count: 20)
        pkt[0] = 0x11
        pkt[1] = devIdx
        pkt[2] = featIdx
        pkt[3] = ((fn & 0x0F) << 4) | 0x0C
        for i in 0..<min(16, params.count) { pkt[4 + i] = params[i] }
        let kr = pkt.withUnsafeBufferPointer {
          IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0x11, $0.baseAddress!, 20)
        }
        guard kr == kIOReturnSuccess else { return nil }
        let dl = Date().addingTimeInterval(timeout)
        while Date() < dl {
          CFRunLoopRunInMode(.defaultMode, 0.015, true)
          if let hit = state.responses.first(where: { r in
            r.count >= 5 && r[0] == 0x11 && r[1] == devIdx && r[2] == featIdx && r[3] == pkt[3]
          }) {
            return hit
          }
        }
        return nil
      }

      // Probe slot 1 (or 0xFF for direct BLE/USB)
      let pid = (IOHIDDeviceGetProperty(dev, kIOHIDProductIDKey as CFString) as? Int) ?? 0
      let isReceiver = pid == NativeLogiHIDTransport.boltPID || NativeLogiHIDTransport.unifyingPIDs.contains(pid)
      let candidateSlots: [UInt8] = isReceiver ? [1, 2, 3, 4, 5, 6] : [0xFF, 1]
      var foundSlot: UInt8?
      var foundIdx: UInt8?
      for slot in candidateSlots {
        var alive = false
        for _ in 0..<3 {
          if let r = sendSync(devIdx: slot, featIdx: 0x00, fn: 0x01, params: [0, 0, 0xAA]),
            r.count >= 7, r[6] == 0xAA
          {
            alive = true
            break
          }
        }
        guard alive else { continue }
        if let f = sendSync(devIdx: slot, featIdx: 0x00, fn: 0x00, params: [0x1B, 0x04]),
          f.count >= 5, f[4] != 0
        {
          foundSlot = slot
          foundIdx = f[4]
          break
        }
      }
      guard let slot = foundSlot, let reprogIdx = foundIdx else { return }
      state.targetSlot = slot
      state.reprogFeatureIdx = reprogIdx

      // Configure divert state for HID++-only controls
      let allDivertable: [UInt16] = [LogiButtonSlot.gesture.cid, LogiButtonSlot.modeShift.cid]
      for cid in allDivertable {
        let shouldDivert = targetCIDs.contains(cid)
        _ = sendSync(
          devIdx: slot, featIdx: reprogIdx, fn: 0x03,
          params: LogiReprogParser.encodeSetCidReporting(cid: cid, divert: shouldDivert)
        )
      }

      state.listening = true
      while true {
        lock.lock()
        let shouldStop = stopping
        lock.unlock()
        if shouldStop { break }
        CFRunLoopRunInMode(.defaultMode, 0.25, false)
      }

      // Cleanly undivert on exit so mouse returns to native hardware behavior
      state.listening = false
      for cid in targetCIDs {
        _ = sendSync(
          devIdx: slot, featIdx: reprogIdx, fn: 0x03,
          params: LogiReprogParser.encodeSetCidReporting(cid: cid, divert: false),
          timeout: 0.12
        )
      }
    }
  }

  /// App-wide coordinator synchronizing Logitech HID++ button bindings, standard `MouseButtons`,
  /// and hardware execution (DPI preset cycling, SmartShift toggle, shortcuts, Qiqiao actions).
  @MainActor @Observable final class LogiButtonCoordinator {
    static let shared = LogiButtonCoordinator()

    var profile: LogiButtonProfile
    private let defaults: UserDefaults
    private let interceptor = LogiHIDButtonInterceptor()
    private var activeQuickAction: ((QuickAction) -> Void)?
    private var activeNotice: ((String) -> Void)?
    private(set) var interceptorActive = false

    init(defaults: UserDefaults = .standard) {
      self.defaults = defaults
      self.profile = LogiButtonProfile.load(from: defaults)
    }

    func action(for slot: LogiButtonSlot, buttons: MouseButtons) -> LogiButtonAction {
      if let stdBtn = slot.standardButtonNumber {
        return LogiButtonAction.matching(binding: buttons.rules.binding(stdBtn, app: nil))
      }
      return profile.action(for: slot)
    }

    func setAction(
      _ action: LogiButtonAction,
      for slot: LogiButtonSlot,
      buttons: MouseButtons,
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
      profile.set(action, for: slot)
      profile.save(to: defaults)
      reconcile()
    }

    func updateDPIPresets(_ presets: [Int]) {
      let clean = Array(Set(presets.filter { (200...8000).contains($0) })).sorted()
      guard !clean.isEmpty else { return }
      profile.dpiPresets = clean
      profile.save(to: defaults)
    }

    func bindAppHooks(quickAction: @escaping (QuickAction) -> Void, notice: @escaping (String) -> Void) {
      activeQuickAction = quickAction
      activeNotice = notice
      reconcile()
    }

    func reconcile() {
      let diverted = profile.divertedSlots
      guard !diverted.isEmpty,
        LogiConflictDetector.liveConflict() == nil,
        !InputConflict.mouse.isRunning
      else {
        stop()
        return
      }
      interceptor.start(divertedSlots: diverted) { [weak self] slot in
        self?.handleDivertedPress(slot)
      }
      interceptorActive = interceptor.isRunning
    }

    func stop() {
      interceptor.stop()
      interceptorActive = false
    }

    private func handleDivertedPress(_ slot: LogiButtonSlot) {
      let action = profile.action(for: slot)
      switch action {
      case .systemDefault, .disabled:
        return
      case .qiqiaoClipboard:
        activeQuickAction?(.pasteList)
      case .qiqiaoCapture:
        activeQuickAction?(.area)
      case .cycleDPI:
        Task { await cycleHardwareDPI() }
      case .toggleSmartShift:
        Task { await toggleHardwareSmartShift() }
      default:
        if let shortcut = action.shortcut {
          Self.postShortcut(shortcut)
        }
      }
    }

    private static func postShortcut(_ shortcut: MouseShortcut) {
      guard AXIsProcessTrusted() && CGPreflightPostEventAccess(),
        let source = CGEventSource(stateID: .hidSystemState),
        let down = CGEvent(keyboardEventSource: source, virtualKey: shortcut.code, keyDown: true),
        let up = CGEvent(keyboardEventSource: source, virtualKey: shortcut.code, keyDown: false)
      else { return }
      down.flags = shortcut.flags
      up.flags = shortcut.flags
      down.post(tap: .cgSessionEventTap)
      up.post(tap: .cgSessionEventTap)
    }

    private func cycleHardwareDPI() async {
      guard LogiConflictDetector.liveConflict() == nil else { return }
      let transport = NativeLogiHIDTransport()
      guard let devices = try? await transport.discoverDevices(),
        let dev = devices.first(where: { $0.supportedHIDPP && $0.awake && $0.capabilities.contains(.adjustableDPI) }),
        let curDPI = dev.hardware.dpi
      else { return }
      let next = profile.nextDPI(after: curDPI)
      if let readback = try? await transport.writeDPI(next, to: dev) {
        activeNotice?("鼠标灵敏度已切换至 \(readback) DPI")
      }
    }

    private func toggleHardwareSmartShift() async {
      guard LogiConflictDetector.liveConflict() == nil else { return }
      let transport = NativeLogiHIDTransport()
      guard let devices = try? await transport.discoverDevices(),
        let dev = devices.first(where: {
          $0.supportedHIDPP && $0.awake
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
