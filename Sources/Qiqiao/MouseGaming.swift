#if !QIQIAO_STORE
  import Foundation

  /// HID++ 0x8110 reports physical slots, not Quartz button numbers. Never infer their order.
  struct GamingButtons {
    typealias Exchange = (_ feature: UInt8, _ function: UInt8, _ parameters: [UInt8]) -> [UInt8]?
    let spy: UInt8
    let onboard: UInt8
    let exchange: Exchange

    func readMapping() -> [UInt8]? {
      guard let response = exchange(spy, 0, []), let n = response.first, (3...16).contains(n),
        let data = exchange(spy, 3, []), data.count >= Int(n)
      else { return nil }
      let map = Array(data.prefix(Int(n)))
      guard map.starts(with: [1, 2, 3]), map.allSatisfy({ $0 <= 16 }) else { return nil }
      return map
    }

    static func extraSlots(_ map: [UInt8]) -> [Int] {
      guard map.starts(with: [1, 2, 3]), map.count <= 16 else { return [] }
      return map.indices.filter { $0 >= 3 && (map[$0] == 0 || (6...16).contains(map[$0])) }
    }

    static func newPresses(previous: UInt16, payload: [UInt8], slots: Set<Int>) -> (UInt16, [Int])?
    {
      guard payload.count >= 2 else { return nil }
      let mask = UInt16(payload[0]) << 8 | UInt16(payload[1])
      let changed = mask & ~previous
      return (mask, slots.filter { (0..<16).contains($0) && changed & (1 << $0) != 0 }.sorted())
    }

    // Only take over from onboard mode. Restore the entire mapping while still in host mode.
    func capture(slots: Set<Int>, run: () -> Void) -> Bool {
      guard !slots.isEmpty, exchange(onboard, 2, [])?.first == 1, let saved = readMapping(),
        slots.isSubset(of: Self.extraSlots(saved))
      else { return false }
      var muted = saved
      for index in slots { muted[index] = 0 }
      var success = false
      var mapped = false
      var started = false
      if exchange(onboard, 1, [2]) != nil, exchange(onboard, 2, [])?.first == 2 {
        mapped = muted != saved
        if !mapped || exchange(spy, 4, muted) != nil, readMapping() == muted {
          started = true
          if exchange(spy, 1, []) != nil {
            run()
            success = true
          }
        }
      }
      if started && exchange(spy, 2, []) == nil { success = false }
      if mapped {
        _ = exchange(spy, 4, saved)
        if readMapping() != saved { success = false }
      }
      _ = exchange(onboard, 1, [1])
      return exchange(onboard, 2, [])?.first == 1 && success
    }
  }

  extension LogiHIDPPSession {
    func gaming(index: UInt8, spy: UInt8, onboard: UInt8) -> GamingButtons {
      GamingButtons(spy: spy, onboard: onboard) { [self] feature, fn, params in
        guard
          let data = request(
            deviceIndex: index, featureIndex: feature, functionID: fn, params: params),
          data.count >= 5
        else { return nil }
        return Array(data.dropFirst(4))
      }
    }
  }
#endif
