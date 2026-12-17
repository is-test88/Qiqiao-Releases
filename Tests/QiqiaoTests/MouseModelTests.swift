#if !QIQIAO_STORE
  import Foundation
  import Testing
  @testable import Qiqiao

  private func mouse(_ name: String, _ pid: Int = 0) -> LogiDevice {
    LogiDevice(
      id: name, modelName: name, connection: .usb, slotIndex: 255, vendorID: 0x046d, productID: pid,
      supportedHIDPP: true, awake: true, charging: false, isCurrent: true, capabilities: [],
      hardware: LogiHardwareSnapshot(), hostChannels: [])
  }

  @Test func receiverNamesAndSmartShiftPreservation() {
    for name in ["G305 Lightspeed Wireless Gaming Mouse", "G604 Wireless Gaming Mouse",
                 "MX Ergo Multi-Device Trackball ", "Wireless Mouse MX Master 2S",
                 "Wireless Mouse MX Master 3", "G502 X LIGHTSPEED"] {
      #expect(mouse(name, 0xC52B).recognized)
    }
    #expect(NativeLogiHIDTransport.encodeSmartShift(mode: .auto, sensitivity: 12) == [2,12,0])
    #expect(NativeLogiHIDTransport.encodeSmartShift(mode: .ratchet, sensitivity: 30) == [2,255,0])
    #expect(NativeLogiHIDTransport.parseSmartShift(from: [17,1,255,1,2,12]) == nil)
  }

  @Test func mouseCatalogCoverage() {
    let models = MouseShell.models
    #expect(models.count == 95)
    #expect(Set(models.map(\.key)).count == 95)
    // OpenLogi lists the M575 business variant under MOUSE despite its trackball shell.
    #expect(
      Set(models.filter { $0.shell.ball }.map(\.key)) == [
        "m570", "m575", "m575_for_business", "mx_ergo", "mx_ergo_s", "ergo_m575s_trackball",
      ])
    for model in models {
      for pid in model.ids {
        let device = mouse("Wireless Mouse", pid)
        #expect(device.shell == model.shell)
        #expect(device.visibleSlots.contains(.middle))
        #expect(!device.visibleSlots.contains(.gesture))
        #expect(!device.canSetDPI)
        #expect(!device.allows(.toggleSmartShift))
        #expect(!device.allows(.cycleDPI))
      }
      for alias in model.aliases {
        #expect(MouseShell.resolve(name: alias, product: 0) == model.shell)
      }
    }
    #expect(mouse("Logitech MX Master 3S for Mac").shell == .master3)
    #expect(mouse("Logitech G502 X PLUS Gaming Mouse").shell == .lightspeed)
    #expect(mouse("Unknown").shell == .generic)
    #expect(mouse("Pebble Mouse 2 M350s").visibleSlots == [.middle])
  }

  @Test func mouseFeatureNegotiation() {
    var device = mouse("MX Master 4")
    device.hardware.divertable = [0xC3, 0xC4, 0x1A0]
    #expect(
      Set(device.visibleSlots) == [
        .middle, .back, .forward, .gesture, .modeShift, .haptic, .thumbWheel,
      ])
    device.awake = false
    #expect(!device.visibleSlots.contains(.haptic))
    var ergo = mouse("MX Ergo S")
    ergo.hardware.divertable = [0xED, 0x5B, 0x5D, 0xD7]
    #expect(
      Set(ergo.visibleSlots) == [.middle, .forward, .back, .modeShift, .tiltLeft, .tiltRight])
    #expect(LogiButtonSlot.modeShift.control(in: ergo.hardware.divertable) == 0xED)
    #expect(LogiButtonSlot.modeShift.control(in: [0xFD]) == 0xFD)
    #expect(MouseProtocol.control([17, 1, 9, 16, 0, 195, 0, 156, 49])?.divertable == true)
    #expect(MouseProtocol.control([17, 1, 9, 16, 0, 195, 0, 156, 1])?.divertable == false)
    #expect(MouseProtocol.control([17, 1, 255, 16, 0, 195, 0, 156, 49]) == nil)
  }

  @Test func mouseDPIAndRateReports() {
    let levels = MouseProtocol.levels([
      0, 100, 224, 1, 0, 200, 224, 2, 1, 244, 224, 5, 3, 232, 224, 10, 7, 208, 224, 20, 19, 136,
      224, 50, 39, 16, 224, 100, 78, 32, 224, 125, 125, 0, 224, 200, 171, 224, 0, 0,
    ])
    #expect(levels?.first == 100)
    #expect(levels?.last == 44000)
    #expect(levels?.contains(32000) == true)
    #expect(levels?.contains(32001) == false)
    #expect(MouseProtocol.levels([0, 100, 224, 0, 1, 244]) == nil)
    #expect(MouseProtocol.levels([0, 100, 224, 1]) == nil)
    #expect(MouseProtocol.levels([3, 32, 6, 64, 12, 128]) == [800, 1600, 3200])
    #expect(NativeLogiHIDTransport.encodeSetDPI(44000) == [0, 171, 224])
    #expect(
      MouseProtocol.extendedWrite(12000, current: [17, 1, 7, 80, 0, 6, 64, 6, 64, 0, 0, 0, 0, 0])
        == [0, 46, 224, 0, 0, 0])
    #expect(
      MouseProtocol.extendedWrite(1600, current: [17, 1, 7, 80, 0, 3, 32, 0, 0, 4, 176, 0, 0, 2])
        == [0, 6, 64, 4, 176, 2])
    #expect(MouseProtocol.rates(mask: 0x8B, extended: false) == [1000: 1, 500: 2, 250: 4, 125: 8])
    #expect(MouseProtocol.rates(mask: 0xC9, extended: true) == [125: 0, 1000: 3, 8000: 6])
  }

  @Test func gamingMappingRestoredAfterCaptureAndFailure() {
    for failed in [false, true] {
      var mode: UInt8 = 1
      var running = false
      let baseline: [UInt8] = [1, 2, 3, 4, 6, 5, 0, 8]
      var map = baseline
      let session = GamingButtons(spy: 9, onboard: 10) { feature, fn, args in
        switch (feature, fn) {
        case (10, 2): return [mode]
        case (10, 1):
          mode = args[0]
          return []
        case (9, 0): return [UInt8(map.count)]
        case (9, 3): return map
        case (9, 4):
          map = args
          return []
        case (9, 1):
          running = true
          return failed ? nil : []
        case (9, 2):
          running = false
          return []
        default: return nil
        }
      }
      #expect(!session.capture(slots: [0]) { Issue.record("primary button captured") })
      let ok = session.capture(slots: [4, 6]) {
        #expect(running && mode == 2)
        #expect(map == [1, 2, 3, 4, 0, 5, 0, 8])
      }
      #expect(ok != failed)
      #expect(mode == 1 && !running && map == baseline)
      mode = 2
      #expect(!session.capture(slots: [4]) {})
      #expect(mode == 2 && map == baseline)
    }
    #expect(
      GamingButtons.newPresses(previous: 1, payload: [1, 17], slots: [0, 4, 8])?.1 == [4, 8])
    #expect(GamingButtons.newPresses(previous: 273, payload: [1, 17], slots: [4, 8])?.1 == [])
  }
  @Test func onlyKnownLogitechModelsEnableEntry() {
    #expect(LogiEntryState.resolve([], permission: true) == .missing)
    #expect(LogiEntryState.resolve([], permission: false) == .permission)
    for name in [
      "Wireless Mouse", "Logitech USB Receiver", "MX Master 99", "MX Master Keyboard", "G50299",
      "Unknown",
    ] {
      #expect(LogiEntryState.resolve([mouse(name)], permission: true) == .unknown)
    }
    for state in [LogiEntryState.checking, .unknown, .missing, .unavailable, .permission] {
      #expect(!state.enabled && !state.hint.isEmpty)
    }
    for model in MouseShell.models {
      let device = mouse(model.key)
      #expect(LogiEntryState.resolve([mouse("Unknown"), device], permission: true).enabled)
    }
    #expect(LogiEntryState.resolve([mouse("Wireless Mouse", 0xB034)], permission: true).enabled)
  }
#endif
