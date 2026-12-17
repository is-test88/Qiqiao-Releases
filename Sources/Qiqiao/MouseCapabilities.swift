#if !QIQIAO_STORE
  import Foundation

  extension LogiButtonSlot {
    var onLeft: Bool {
      [.thumbWheel, .gesture, .back, .forward, .haptic, .tiltLeft].contains(self)
    }

    func control(in ids: Set<UInt16>) -> UInt16? {
      let aliases: [UInt16]
      switch self {
      case .modeShift: aliases = [0xC4, 0xED, 0xFD]
      case .back: aliases = [0x53, 0xBD, 0xCE, 0xDB]
      case .forward: aliases = [0x56, 0xCF]
      default: aliases = [cid]
      }
      return aliases.first(where: ids.contains)
    }
  }

  extension LogiButtonAction {
    var hardwareAction: Bool { self == .cycleDPI || self == .toggleSmartShift }
  }

  extension LogiDevice {
    var recognized: Bool { vendorID == 0x046D && shell != .generic }
    var shell: MouseShell { MouseShell.resolve(name: modelName, product: productID) }
    var canSetDPI: Bool {
      hardware.dpi != nil && hardware.dpiMin < hardware.dpiMax
        && (capabilities.contains(.adjustableDPI) || capabilities.contains(.extendedDPI))
    }
    func allows(_ action: LogiButtonAction) -> Bool {
      switch action {
      case .cycleDPI: canSetDPI
      case .toggleSmartShift: hardware.smartShiftMode != nil
      default: true
      }
    }
    var visibleSlots: [LogiButtonSlot] {
      LogiButtonSlot.allCases.filter { slot in
        switch slot {
        case .middle: true
        case .back, .forward: shell.sideKeys || slot.control(in: hardware.controls) != nil
        case .thumbWheel: shell.masterStyle || capabilities.contains(.thumbWheel)
        default: awake && slot.control(in: hardware.divertable) != nil
        }
      }
    }
  }

  enum MouseProtocol {
    static func rates(mask: UInt8, extended: Bool) -> [Int: UInt8] {
      var rates: [Int: UInt8] = [:]
      for bit in 0..<(extended ? 7 : 8) where mask & (1 << bit) != 0 {
        let hz = extended ? 125 << bit : Int((1000.0 / Double(bit + 1)).rounded())
        rates[hz] = UInt8(extended ? bit : bit + 1)
      }
      return rates
    }

    static func control(_ report: [UInt8]) -> (id: UInt16, divertable: Bool)? {
      guard report.count >= 9, report[0] == 0x11, report[2] != 0xFF else { return nil }
      return (UInt16(report[4]) << 8 | UInt16(report[5]), report[8] & 0x20 != 0)
    }

    // The 13-byte range pages can split a big-endian word across two reports.
    static func levels(_ bytes: [UInt8]) -> [Int]? {
      var result = Set<Int>()
      var previous: Int?
      var step: Int?
      for i in stride(from: 0, to: bytes.count - 1, by: 2) {
        let n = Int(bytes[i]) * 256 + Int(bytes[i + 1])
        if n == 0 { break }
        if n >= 0xE000 {
          guard n > 0xE000, previous != nil, step == nil else { return nil }
          step = n - 0xE000
        } else {
          guard n >= 50 else { return nil }
          if let low = previous, let delta = step {
            guard n > low else { return nil }
            result.formUnion(stride(from: low, through: n, by: delta))
            step = nil
          }
          result.insert(n)
          previous = n
        }
      }
      return step == nil && !result.isEmpty ? result.sorted() : nil
    }

    static func extendedWrite(_ dpi: Int, current: [UInt8]) -> [UInt8]? {
      guard current.count >= 14, current[0] == 0x11, current[2] != 0xFF, current[4] == 0,
        current[13] <= 3, (50..<0xE000).contains(dpi)
      else { return nil }
      // Leave an independently configured Y axis and lift-off distance intact.
      let x = [UInt8(dpi >> 8), UInt8(dpi & 255)]
      let y = current[9...10].elementsEqual(current[5...6]) ? x : Array(current[9...10])
      return [0] + x + y + [current[13]]
    }
  }
#endif
