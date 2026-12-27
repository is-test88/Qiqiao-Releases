#if !QIQIAO_STORE
  import CoreGraphics
  import Foundation
  import Testing
  @testable import Qiqiao

  private final class MockLogiTransport: LogiHIDTransport, @unchecked Sendable {
    var discoveryCount = 0
    var hasPermission = true
    var devices: [LogiDevice] = []
    var forcedReadbackDPI: Int?
    var switchedChannels: [(deviceID: String, channel: Int)] = []

    func checkPermission() -> Bool { hasPermission }

    func discoverDevices() async throws -> [LogiDevice] {
      guard hasPermission else { throw LogiHIDError.permissionDenied }
      discoveryCount += 1
      return devices
    }

    func writeDPI(_ dpi: Int, to device: LogiDevice) async throws -> Int {
      guard hasPermission else { throw LogiHIDError.permissionDenied }
      guard device.awake else { throw LogiHIDError.deviceAsleep }
      let actual = forcedReadbackDPI ?? dpi
      if let idx = devices.firstIndex(where: { $0.id == device.id }) {
        devices[idx].hardware.dpi = actual
      }
      return actual
    }

    func writeSmartShift(mode: LogiSmartShiftMode, sensitivity: Int, to device: LogiDevice) async throws -> (LogiSmartShiftMode, Int) {
      guard hasPermission else { throw LogiHIDError.permissionDenied }
      guard device.awake else { throw LogiHIDError.deviceAsleep }
      if let idx = devices.firstIndex(where: { $0.id == device.id }) {
        devices[idx].hardware.smartShiftMode = mode
        devices[idx].hardware.smartShiftSensitivity = sensitivity
      }
      return (mode, sensitivity)
    }

    func switchHost(channel: Int, on device: LogiDevice) async throws {
      guard hasPermission else { throw LogiHIDError.permissionDenied }
      guard device.awake else { throw LogiHIDError.deviceAsleep }
      switchedChannels.append((device.id, channel))
    }
  }

  private func mxMaster3S(id: String, connection: LogiConnectionKind, slot: UInt8?, awake: Bool = true) -> LogiDevice {
    LogiDevice(
      id: id,
      modelName: "MX Master 3S",
      connection: connection,
      slotIndex: slot,
      vendorID: 0x046D,
      productID: connection == .bolt ? 0xC548 : 0xB034,
      supportedHIDPP: true,
      awake: awake,
      batteryPercent: 85,
      charging: false,
      isCurrent: true,
      capabilities: [.root, .featureSet, .deviceName, .unifiedBattery, .adjustableDPI, .smartShiftEnhanced, .changeHost, .hostsInfo],
      hardware: LogiHardwareSnapshot(dpi: 1000, dpiMin: 200, dpiMax: 8000, dpiStep: 50, smartShiftMode: .auto, smartShiftSensitivity: 40),
      hostChannels: [
        LogiHostChannel(index: 1, name: "MacBook Pro", paired: true, current: true),
        LogiHostChannel(index: 2, name: "Mac Studio", paired: true, current: false),
        LogiHostChannel(index: 3, name: "未配对", paired: false, current: false),
      ]
    )
  }

  private final class MockButtonCapture: LogiButtonCapture {
    var starts: [[LogiButtonSlot]] = []
    var stopCount = 0
    var status: (@MainActor @Sendable (LogiButtonCaptureStatus) -> Void)?

    func stop() { stopCount += 1 }
    func drain() {}
    func start(device: LogiDevice, slots: [LogiButtonSlot], gaming: Set<Int>,
      gamePress: @escaping @MainActor @Sendable (Int) -> Void,
      status: @escaping @MainActor @Sendable (LogiButtonCaptureStatus) -> Void,
      onPress: @escaping @MainActor @Sendable (LogiButtonSlot) -> Void
    ) {
      starts.append(slots)
      self.status = status
    }
  }

  @MainActor @Test func logiCloseButtonCaptureSurvivesRoutineReconcileAndRecoversAfterDisconnect() async throws {
    let suite = "LogiButtonCaptureTests.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var profile = LogiButtonProfile()
    profile.set(.closeTab, for: .gesture)
    profile.save(to: defaults)
    let transport = MockLogiTransport()
    var device = mxMaster3S(id: "bolt-slot-1", connection: .bolt, slot: 1)
    device.hardware.divertable = [0x00C3]
    let capture = MockButtonCapture()
    let coordinator = LogiButtonCoordinator(defaults: defaults, interceptor: capture,
      transport: transport, retryDelay: .milliseconds(10))
    defer { coordinator.stop() }

    func waitUntil(_ condition: () -> Bool) async throws {
      let deadline = ContinuousClock.now + .seconds(2)
      while !condition(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(2))
      }
      try #require(condition())
    }

    coordinator.reconcile()
    try await waitUntil { transport.discoveryCount >= 1 }
    #expect(capture.starts.isEmpty)
    transport.devices = [device]
    try await waitUntil { capture.starts.count == 1 }
    let first = try #require(capture.status)
    first(.started(complete: true))
    coordinator.reconcile()
    coordinator.reconcile()
    #expect(coordinator.interceptorActive)
    #expect(capture.stopCount == 0)
    #expect(capture.starts == [[.gesture]])

    first(.stopped)
    #expect(!coordinator.interceptorActive)
    first(.started(complete: true))
    #expect(!coordinator.interceptorActive)
    try await waitUntil { capture.starts.count == 2 }
    let second = try #require(capture.status)
    second(.started(complete: true))
    #expect(coordinator.interceptorActive)
    second(.stopped)
    coordinator.stop()
    try await Task.sleep(for: .milliseconds(30))
    #expect(capture.starts == [[.gesture], [.gesture]])
  }

  @MainActor @Test func logiCloseBalancesCommandAndPreservesPhysicalKeys() throws {
    let close = try #require(LogiButtonAction.closeTab.shortcut)
    let events = LogiButtonCoordinator.shortcutEvents(close, physicalFlags: .maskAlphaShift)
    #expect(events.map(\.type) == [.flagsChanged, .keyDown, .keyUp, .flagsChanged])
    #expect(events.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [55, 13, 13, 55])
    #expect(events.map(\.flags) == [.maskCommand, .maskCommand, .maskCommand, .maskAlphaShift])
    let held = LogiButtonCoordinator.shortcutEvents(close, physicalFlags: .maskCommand)
    #expect(held.map(\.type) == [.keyDown, .keyUp])
    #expect(held.allSatisfy { $0.flags.contains(.maskCommand) })
  }

  @Test func logiProbeRequiresUninterruptedIdleAndReconnectClearsStalePress() {
    var monitor = LogiReportingMonitor()
    let now = ContinuousClock.now
    monitor.activity(at: now)
    #expect(monitor.probeDue(at: now + .seconds(8)) == false)
    monitor.activity(at: now + .seconds(10))
    #expect(monitor.probeDue(at: now + .seconds(29)) == false)
    #expect(monitor.probeDue(at: now + .seconds(30)) == true)
    #expect(monitor.probeDue(at: now + .seconds(31)) == false)
    #expect(monitor.newPresses([195]) == [195])
    monitor.activity(at: now + .seconds(32), reconnect: true)
    #expect(monitor.newPresses([195]) == [195])
  }

  @Test func logiLateRepliesNeverReleaseCaptureOrRepeatHeldButtons() {
    var monitor = LogiReportingMonitor()
    let gesture: UInt16 = 0xC3
    let other: UInt16 = 0xC4
    let now = ContinuousClock.now
    #expect(monitor.newPresses([gesture, other]) == [gesture, other])
    for reply: Bool? in [nil, nil, true, nil, true] {
      #expect(monitor.needsRepair(gesture, diverted: reply, now: now) == false)
      #expect(monitor.newPresses([gesture, other]).isEmpty)
    }
    #expect(monitor.newPresses([other]).isEmpty)
    #expect(monitor.newPresses([gesture, other]) == [gesture])
    #expect(monitor.needsRepair(gesture, diverted: false, now: now) == true)
    #expect(monitor.newPresses([gesture, other]) == [gesture])
    #expect(monitor.needsRepair(gesture, diverted: false, now: now + .milliseconds(150)) == false)
    #expect(monitor.newPresses([gesture, other]).isEmpty)
    #expect(monitor.needsRepair(gesture, diverted: false, now: now + .seconds(3)) == true)
    #expect(LogiReprogParser.isDiverted([0x11, 1, 9, 0x31, 0, 0xC3, 2], cid: gesture) == nil)
  }

  @Test func hidppPacketEncodingAndConflictDetectionWorkAccurately() {
    let pkt = NativeLogiHIDTransport.buildLongPacket(
      deviceIndex: 0x01, featureIndex: 0x07, functionID: 0x03,
      params: NativeLogiHIDTransport.encodeSetDPI(1600)
    )
    #expect(pkt.count == 20)
    #expect(pkt[0] == 0x11 && pkt[1] == 0x01 && pkt[2] == 0x07)
    #expect(pkt[4] == 0x00 && pkt[5] == 0x06 && pkt[6] == 0x40) // 1600 == 0x0640
    #expect(NativeLogiHIDTransport.parseCurrentDPI(from: pkt) == 1600)

    let hostPayload = NativeLogiHIDTransport.encodeChangeHost(channelOneBased: 2)
    #expect(hostPayload == [0x01])

    #expect(LogiConflictDetector.activeConflict(running: [("com.logi.optionsplus.agent", "Logi Options+")]) == "Logi Options+")
    #expect(LogiConflictDetector.activeConflict(running: [("org.openlogi.agent", "OpenLogi Agent")]) == "OpenLogi")
    #expect(LogiConflictDetector.activeConflict(running: [("com.openlogi.app", "OpenLogi")]) == "OpenLogi")
    #expect(LogiConflictDetector.activeConflict(running: [("com.apple.finder", "Finder")]) == nil)

    // Real MX Master 3S Bolt DPI list response: 200..8000 step 50
    let dpiListResp: [UInt8] = [0x11, 0x01, 0x0D, 0x1A, 0x00, 0x00, 0xC8, 0xE0, 0x32, 0x1F, 0x40, 0x00]
    let range = NativeLogiHIDTransport.parseDPIList(from: dpiListResp)
    #expect(range?.min == 200 && range?.max == 8000 && range?.step == 50)

    // Real MX Master 3S SmartShift 0x2110 response: wheelMode=2, autoDisengage=10
    let ssAuto = NativeLogiHIDTransport.parseSmartShift(from: [0x11, 0x01, 0x0E, 0x0A, 0x02, 0x0A, 0x0A])
    #expect(ssAuto?.mode == .auto && ssAuto?.sensitivity == 10)
    let ssFree = NativeLogiHIDTransport.parseSmartShift(from: [0x11, 0x01, 0x0E, 0x0A, 0x01, 0xFF, 0xFF])
    #expect(ssFree?.mode == .freeSpin)
    let ssRatchet = NativeLogiHIDTransport.parseSmartShift(from: [0x11, 0x01, 0x0E, 0x0A, 0x02, 0xFF, 0xFF])
    #expect(ssRatchet?.mode == .ratchet)

    // Real MX Master 3S 0x1B04 ReprogControlsV4 divert encoding & event parsing
    let divertGesture = LogiReprogParser.encodeSetCidReporting(cid: LogiButtonSlot.gesture.cid, divert: true)
    #expect(divertGesture == [0x00, 0xC3, 0x03, 0x00, 0x00])
    let undivertMode = LogiReprogParser.encodeSetCidReporting(cid: LogiButtonSlot.modeShift.cid, divert: false)
    #expect(undivertMode == [0x00, 0xC4, 0x02, 0x00, 0x00])
    #expect(LogiReprogParser.isDiverted([0x11, 1, 9, 0x21, 0, 0xC3, 1], cid: 0xC3) == true)
    #expect(LogiReprogParser.isDiverted([0x11, 1, 9, 0x21, 0, 0xC3, 0], cid: 0xC3) == false)
    #expect(LogiReprogParser.isDiverted([0x11, 1, 9, 0x21, 0, 0xC4, 1], cid: 0xC3) == nil)
    #expect(LogiReprogParser.isDiverted([0x11, 1, 9, 0x21, 0, 0xC3], cid: 0xC3) == nil)
    let eventFrame: [UInt8] = [0x11, 0x01, 0x09, 0x00, 0x00, 0xC3, 0x00, 0xC4, 0x00, 0x00, 0x00, 0x00]
    let cids = LogiReprogParser.pressedCIDs(from: eventFrame, expectedFeatureIndex: 0x09)
    #expect(cids == Set([0x00C3, 0x00C4]))

    // LogiButtonProfile persistence, diverted slot derivation & DPI cycling
    var profile = LogiButtonProfile()
    profile.set(.closeTab, for: .gesture)
    profile.set(.cycleDPI, for: .modeShift)
    #expect(profile.divertedSlots.contains(.gesture))
    #expect(profile.divertedSlots.contains(.modeShift))
    #expect(profile.nextDPI(after: 1000) == 1500)
    #expect(profile.nextDPI(after: 1500) == 2400)
    #expect(profile.nextDPI(after: 2400) == 1000)
  }

  @MainActor
  @Test func mouseEntryReusesOnlyFreshMatchingHardware() async throws {
    let transport = MockLogiTransport()
    let controller = MyMouseController(transport: transport, conflictProvider: { nil })
    var identity = mxMaster3S(id: "A", connection: .bolt, slot: 1, awake: false)
    identity.hardware = LogiHardwareSnapshot()
    controller.prepare([identity])
    #expect(controller.selectedDevice?.connection == .bolt)
    #expect(controller.readingDetails && controller.baselines.isEmpty)
    transport.devices = [mxMaster3S(id: "A", connection: .bolt, slot: 1)]
    await controller.loadDetails()
    #expect(!controller.readingDetails && controller.baselines["A"]?.dpi == 1000)
    controller.prepare([identity])
    await controller.loadDetails()
    #expect(transport.discoveryCount == 1)
    #expect(controller.selectedDevice?.hardware.dpi == 1000)
    await controller.refresh()
    #expect(transport.discoveryCount == 2)
    let replacement = mxMaster3S(id: "B", connection: .bolt, slot: 2, awake: false)
    controller.prepare([replacement])
    #expect(controller.readingDetails && controller.selectedID == "B")
    transport.devices = [replacement]
    await controller.loadDetails()
    #expect(controller.baselines["B"] == nil)
    transport.devices = []
    await controller.loadDetails()
    #expect(transport.discoveryCount == 4)
    #expect(controller.selectedDevice == nil && !controller.readingDetails)
  }

  @MainActor
  @Test func liveBoltHardwareReadOnlyDiscoveryAndConflictGuard() async throws {
    guard ProcessInfo.processInfo.environment["QIQIAO_LIVE_HARDWARE_TEST"] == "1" else { return }
    let controller = MyMouseController()
    await controller.refresh()
    print("[Live HID++] conflict=\(controller.conflictApp ?? "none") needsPermission=\(controller.needsPermission) devices=\(controller.devices.count)")
    for d in controller.devices {
      print(
        "[Live HID++] id=\(d.id) model='\(d.modelName)' conn=\(d.connection.rawValue) slot=\(String(describing: d.slotIndex)) "
          + "battery=\(d.batteryPercent.map { "\($0)%" } ?? "?") dpi=\(d.hardware.dpi.map(String.init) ?? "?") "
          + "range=\(d.hardware.dpiMin)..\(d.hardware.dpiMax)/\(d.hardware.dpiStep) "
          + "smartShift=\(d.hardware.smartShiftMode?.rawValue ?? "?")(\(d.hardware.smartShiftSensitivity.map(String.init) ?? "?")) "
          + "hosts=\(d.hostChannels.map { "\($0.index):\($0.name)[paired=\($0.paired),cur=\($0.current)]" }.joined(separator: ", "))"
      )
    }
    let hidppDevices = controller.devices.filter(\.supportedHIDPP)
    #expect(!hidppDevices.isEmpty)
    if let mx = hidppDevices.first {
      #expect(mx.modelName.contains("MX"))
      if mx.awake {
        #expect(mx.hardware.dpi != nil)
        #expect(mx.batteryPercent != nil)
        #expect(!mx.hostChannels.isEmpty)
        if controller.conflictApp != nil {
          let blocked = await controller.applyDPI((mx.hardware.dpi ?? 1500) + 50, to: mx.id)
          #expect(!blocked)
          #expect(controller.statusMessage.contains("停止写入"))
        }
      } else {
        // Real sleeping MX Master 3S verified via Bolt 0xB5 pairing registers!
        let blocked = await controller.applyDPI(1600, to: mx.id)
        #expect(!blocked)
        #expect(controller.statusMessage.contains("休眠"))
        print("[Live HID++] Sleeping device verified: model='\(mx.modelName)' id=\(mx.id) prompt='\(controller.statusMessage)'")
      }
    }
  }

  @MainActor
  @Test func liveBoltHardwareWriteReadbackRestoreAndJointWheelCheck() async throws {
    guard ProcessInfo.processInfo.environment["QIQIAO_LIVE_HARDWARE_WRITE_TEST"] == "1" else { return }
    let controller = MyMouseController()
    await controller.refresh()
    #expect(controller.conflictApp == nil)
    #expect(!controller.needsPermission)
    let mx = try #require(controller.devices.first(where: { $0.supportedHIDPP }))
    let origDPI = try #require(mx.hardware.dpi)
    let origSSMode = try #require(mx.hardware.smartShiftMode)
    let origSSSens = try #require(mx.hardware.smartShiftSensitivity)
    print("[Live Write] Baseline: model='\(mx.modelName)' DPI=\(origDPI) SmartShift=\(origSSMode.rawValue)(\(origSSSens))")

    // 1. Write DPI -> Readback -> Verify
    let targetDPI1 = origDPI == 1600 ? 1800 : 1600
    let ok1 = await controller.applyDPI(targetDPI1, to: mx.id)
    #expect(ok1)
    #expect(controller.selectedDevice?.hardware.dpi == targetDPI1)
    print("[Live Write] Step 1 DPI \(origDPI) -> \(targetDPI1): ok=\(ok1) readback=\(controller.selectedDevice?.hardware.dpi ?? -1)")

    // 2. Write second DPI -> Readback -> Verify
    let targetDPI2 = origDPI == 2000 ? 2200 : 2000
    let ok2 = await controller.applyDPI(targetDPI2, to: mx.id)
    #expect(ok2)
    #expect(controller.selectedDevice?.hardware.dpi == targetDPI2)
    print("[Live Write] Step 2 DPI \(targetDPI1) -> \(targetDPI2): ok=\(ok2) readback=\(controller.selectedDevice?.hardware.dpi ?? -1)")

    // 3. SmartShift cycle: freeSpin -> ratchet -> auto(25)
    let okFree = await controller.applySmartShift(mode: .freeSpin, sensitivity: origSSSens, to: mx.id)
    #expect(okFree)
    #expect(controller.selectedDevice?.hardware.smartShiftMode == .freeSpin)
    print("[Live Write] Step 3a SmartShift -> freeSpin: ok=\(okFree) readback=\(controller.selectedDevice?.hardware.smartShiftMode?.rawValue ?? "?")")

    let okRatchet = await controller.applySmartShift(mode: .ratchet, sensitivity: origSSSens, to: mx.id)
    #expect(okRatchet)
    #expect(controller.selectedDevice?.hardware.smartShiftMode == .ratchet)
    print("[Live Write] Step 3b SmartShift -> ratchet: ok=\(okRatchet) readback=\(controller.selectedDevice?.hardware.smartShiftMode?.rawValue ?? "?")")

    let testSens = origSSSens == 25 ? 30 : 25
    let okAuto = await controller.applySmartShift(mode: .auto, sensitivity: testSens, to: mx.id)
    #expect(okAuto)
    #expect(controller.selectedDevice?.hardware.smartShiftMode == .auto)
    #expect(controller.selectedDevice?.hardware.smartShiftSensitivity == testSens)
    print("[Live Write] Step 3c SmartShift -> auto(\(testSens)): ok=\(okAuto) readback=\(controller.selectedDevice?.hardware.smartShiftMode?.rawValue ?? "?")(\(controller.selectedDevice?.hardware.smartShiftSensitivity ?? -1))")

    // 4. Joint regression with R3a LongCapture smooth-wheel bypass: must not disturb mouse hardware state
    let wheel = Wheel()
    let prevSmooth = wheel.smoothY
    wheel.smoothY = true
    wheel.setLongCaptureBypass(true)
    #expect(wheel.longCaptureBypass)
    wheel.setLongCaptureBypass(false)
    #expect(!wheel.longCaptureBypass)
    #expect(wheel.smoothY == true)
    wheel.smoothY = prevSmooth

    // 5. Restore baseline via controller
    #expect(controller.canRestoreBaseline(for: mx.id))
    let restored = await controller.restoreBaseline(for: mx.id)
    #expect(restored)
    print("[Live Write] Step 4 Restore baseline: ok=\(restored) status='\(controller.statusMessage)'")

    // 6. Fresh independent cold transport readback to prove hardware state is truly restored
    let coldTransport = NativeLogiHIDTransport()
    let freshDevices = try await coldTransport.discoverDevices()
    let freshMX = try #require(freshDevices.first(where: { $0.id == mx.id }))
    print("[Live Write] Step 5 Cold readback: DPI=\(freshMX.hardware.dpi ?? -1) SmartShift=\(freshMX.hardware.smartShiftMode?.rawValue ?? "?")(\(freshMX.hardware.smartShiftSensitivity ?? -1))")
    #expect(freshMX.hardware.dpi == origDPI)
    #expect(freshMX.hardware.smartShiftMode == origSSMode)
    #expect(freshMX.hardware.smartShiftSensitivity == origSSSens)
  }

  @MainActor
  @Test func hostSwitchCannotFollowSelectionOrReusedPairing() async throws {
    let mock = MockLogiTransport()
    var original = mxMaster3S(id: "one", connection: .bolt, slot: 1)
    let other = mxMaster3S(id: "two", connection: .bolt, slot: 2)
    mock.devices = [original, other]
    let controller = MyMouseController(transport: mock, conflictProvider: { nil })
    await controller.refresh()
    let request = try #require(LogiHostSwitch(original.hostChannels[1], on: original))
    controller.selectedID = other.id
    #expect(await controller.switchHost(request) == false)
    controller.selectedID = original.id
    original.hostChannels[1] = LogiHostChannel(index: 2, name: "另一台电脑", paired: true, current: false)
    mock.devices = [original, other]
    await controller.refresh()
    #expect(await controller.switchHost(request) == false)
    mock.devices = [other]
    await controller.refresh()
    #expect(await controller.switchHost(request) == false)
    #expect(mock.switchedChannels.isEmpty)
    let fresh = try #require(LogiHostSwitch(other.hostChannels[1], on: other))
    #expect(await controller.switchHost(fresh))
    #expect(mock.switchedChannels.count == 1 && mock.switchedChannels.first?.deviceID == other.id)
  }

  @MainActor @Test func myMouseDiscoveryReadbackRestoreConflictYieldAndEasySwitchSafety() async throws {
    let mock = MockLogiTransport()
    // Bolt slot 1 + Bolt slot 2 (multi-device on one receiver) + Bluetooth dual same-model MX Master 3S
    let bolt1 = mxMaster3S(id: "bolt-slot-1", connection: .bolt, slot: 1)
    let bolt2 = mxMaster3S(id: "bolt-slot-2", connection: .bolt, slot: 2, awake: false)
    let ble = mxMaster3S(id: "ble-direct", connection: .bluetooth, slot: nil)
    mock.devices = [bolt1, bolt2, ble]

    final class ConflictBox: @unchecked Sendable { var value: String? }
    let activeConflict = ConflictBox()
    let controller = MyMouseController(transport: mock, conflictProvider: { activeConflict.value })

    // 1. Discover lists all 3 devices individually
    await controller.refresh()
    #expect(controller.devices.count == 3)
    #expect(controller.selectedDevice?.id == "bolt-slot-1")

    // 2. Write DPI & readback verification
    let okDPI = await controller.applyDPI(2400, to: "bolt-slot-1")
    #expect(okDPI)
    #expect(controller.devices[0].hardware.dpi == 2400)
    #expect(controller.canRestoreBaseline(for: "bolt-slot-1"))

    // 3. Readback mismatch shows actual hardware value & returns false
    mock.forcedReadbackDPI = 2000
    let mismatched = await controller.applyDPI(3200, to: "bolt-slot-1")
    #expect(!mismatched)
    #expect(controller.devices[0].hardware.dpi == 2000)
    #expect(controller.statusMessage.contains("2000"))
    mock.forcedReadbackDPI = nil

    // 4. Restore baseline returns mouse to original 1000 DPI
    let restored = await controller.restoreBaseline(for: "bolt-slot-1")
    #expect(restored)
    #expect(controller.devices[0].hardware.dpi == 1000)

    // 5. Sleeping device refuses write and prompts user to wake mouse
    let sleepResult = await controller.applyDPI(1600, to: "bolt-slot-2")
    #expect(!sleepResult)
    #expect(controller.statusMessage.contains("休眠"))

    // 6. Competing software yields immediately without writing
    activeConflict.value = "Logi Options+"
    let blocked = await controller.applyDPI(4000, to: "bolt-slot-1")
    #expect(!blocked)
    #expect(controller.conflictApp == "Logi Options+")
    #expect(controller.devices[0].hardware.dpi == 1000)
    activeConflict.value = nil

    // 7. Easy-Switch rejects unpaired channel 3, accepts paired channel 2, and guards identity after disconnect
    #expect(LogiHostSwitch(bolt1.hostChannels[0], on: bolt1) == nil)
    #expect(LogiHostSwitch(bolt1.hostChannels[2], on: bolt1) == nil)
    let request = try #require(LogiHostSwitch(bolt1.hostChannels[1], on: bolt1))
    let switched = await controller.switchHost(request)
    #expect(switched)
    #expect(mock.switchedChannels.last?.channel == 2)
    #expect(controller.lastDisconnectedForHostSwitch == "bolt-slot-1")

    // If bolt-slot-1 disappears and another mouse takes its place, stale deviceID must NEVER write to the other mouse
    mock.devices = [ble]
    await controller.refresh()
    let wrongTarget = await controller.applyDPI(3600, to: "bolt-slot-1")
    #expect(!wrongTarget)
    #expect(controller.devices.first?.hardware.dpi == 1000)
  }
#endif
