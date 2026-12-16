import AppKit

enum WheelFeel: String, CaseIterable {
  case gentle = "轻柔"
  case standard = "标准"
  case quick = "跟手"
  var duration: Double {
    switch self {
    case .gentle: 0.490
    case .standard: 0.320
    case .quick: 0.170
    }
  }
}
enum WheelKey: String, CaseIterable {
  case none = "未设置"
  case option = "⌥ Option"
  case shift = "⇧ Shift"
  case command = "⌘ Command"

  var flag: CGEventFlags {
    switch self {
    case .none: []
    case .option: .maskAlternate
    case .shift: .maskShift
    case .command: .maskCommand
    }
  }
}

enum WheelAction: String, CaseIterable {
  case accelerate = "滚动距离加倍"
  case invert = "临时切换平滑"
  case bypass = "使用系统滚动"
}

struct WheelKeys: Equatable {
  static var mouseDefaults: Self {
    var keys = Self()
    keys[.accelerate] = .option
    keys[.invert] = .shift
    keys[.bypass] = .command
    return keys
  }

  static let mask: CGEventFlags = [.maskControl, .maskCommand, .maskAlternate, .maskShift]
  private var bindings: [WheelAction: WheelKey] = [:]
  subscript(_ action: WheelAction) -> WheelKey {
    get { bindings[action] ?? .none }
    set {
      bindings = bindings.filter { $0.value != newValue }
      if newValue == .none {
        bindings.removeValue(forKey: action)
      } else {
        bindings[action] = newValue
      }
    }
  }

  func owner(_ key: WheelKey) -> WheelAction? {
    bindings.first { $0.value == key }?.key
  }

  // Only an explicitly assigned single modifier can opt into processing.
  // Keep Control (accessibility zoom), chords and unbound keys native.
  func mode(flags: CGEventFlags, smoothX: Bool, smoothY: Bool) -> WheelMode? {
    let held = flags.intersection(Self.mask)
    if held.isEmpty { return WheelMode(x: smoothX, y: smoothY) }
    switch bindings.first(where: { $0.value.flag == held })?.key {
    case .accelerate where smoothX || smoothY:
      return WheelMode(x: smoothX, y: smoothY, multiplier: 2)
    case .invert:
      return WheelMode(x: !smoothX, y: !smoothY)
    case .bypass, .accelerate, nil: return nil
    }
  }
}

struct WheelMode: Equatable {
  let x: Bool
  let y: Bool
  var multiplier = 1
  func displacement(_ event: CGEvent, tuning: WheelTuning, horizontal: Bool, vertical: Bool,
                    recoverLines: Bool = false)
    -> (x: Int, y: Int)?
  {
    guard let d = tuning.displacement(event, smoothX: x, smoothY: y, recoverLines: recoverLines) else { return nil }
    return (
      d.x * (horizontal ? -multiplier : multiplier), d.y * (vertical ? -multiplier : multiplier)
    )
  }
}

struct WheelTuning: Equatable {
  var minimum = 0
  var gain = 100
  var durationPercent = 100
  var keys = WheelKeys()

  func milliseconds(_ feel: WheelFeel) -> Int {
    Int((feel.duration * 10 * Double(min(250, max(50, durationPercent)))).rounded())
  }

  // Scale the total distance once per hardware event, never once per animation frame.
  func distance(_ pixels: Int) -> Int {
    guard pixels != 0 else { return 0 }
    let magnitude = abs(min(4096, max(-4096, pixels)))
    let scaled = (magnitude * min(250, max(50, gain)) + 50) / 100
    return pixels.signum() * max(1, min(64, minimum), scaled)
  }

  func displacement(_ event: CGEvent, smoothX: Bool, smoothY: Bool,
                    recoverLines: Bool = false) -> (x: Int, y: Int)? {
    let dx = Int(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))
    var dy = Int(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
    // Some mouse drivers only report line units at low speeds. Do not
    // manufacture a component for mixed-axis input or precision devices.
    if recoverLines, smoothY, minimum == 0, dx == 0, dy == 0,
       event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 {
      let lines = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
      let fixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
      if lines != 0 || fixed != 0 {
        dy = lines != 0 ? Int(lines.signum()) : (fixed > 0 ? 1 : -1)
      }
    }
    // Do not swallow a mixed event if an axis is disabled or lacks a pixel equivalent.
    guard dx != 0 || dy != 0, (-4096...4096).contains(dx), (-4096...4096).contains(dy),
      dx != 0
        ? smoothX
        : (event.getIntegerValueField(.scrollWheelEventDeltaAxis2) == 0
          && event.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis2) == 0),
      dy != 0
        ? smoothY
        : (event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 0
          && event.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1) == 0)
    else { return nil }
    // The global wheel path applies speed after recovering the physical tick.
    // Applying it here as well would scale the same motion twice.
    let normalize = recoverLines && minimum == 0
      && event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0
    return (distance(dx), normalize ? min(4096, max(-4096, dy)) : distance(dy))
  }
}

extension WheelFeel {
  // Blend a soft start with immediate response. Both curves end at rest.
  func progress(_ t: Double) -> Double {
    let u = min(1, max(0, t))
    let soft = u * u * (3 - 2 * u)
    let direct = u * (2 - u)
    let response: Double = switch self {
    case .gentle: 0.15
    case .standard: 0.55
    case .quick: 0.95
    }
    return soft + response * (direct - soft)
  }
}

struct WheelMotion {
  private struct Impulse {
    let start: Double
    var pixels: Int
  }
  private(set) var remaining = 0
  private var impulses: [Impulse] = []
  private var started = false

  mutating func add(_ pixels: Int, at time: Double) {
    guard pixels != 0 else { return }
    if remaining.signum() != pixels.signum() {
      impulses.removeAll(keepingCapacity: true)
      remaining = 0
      started = false
    }
    // Keep each notch's velocity intact when the next one arrives. Coalesce
    // within 2 ms, below one display refresh even at 240 Hz.
    if let last = impulses.last, time - last.start < 0.002 {
      impulses[impulses.count - 1].pixels += pixels
    } else {
      impulses.append(Impulse(start: time, pixels: pixels))
    }
    remaining += pixels
  }
  mutating func take(at time: Double, feel: WheelFeel, tuning: WheelTuning = WheelTuning()) -> Int {
    guard remaining != 0 else { return 0 }
    let duration = Double(tuning.milliseconds(feel)) / 1000
    var rest = 0.0
    var expired = 0
    for impulse in impulses {
      let t = (time - impulse.start) / duration
      if t >= 1 { expired += 1; continue }
      rest += Double(impulse.pixels) * (1 - feel.progress(t))
    }
    // Round once across all overlapping notches, never per pulse.
    // An isolated 1–3 px tick can otherwise sit still for half the easing
    // duration. Advance one pixel on the first frame, borrowing from this
    // tick's budget. Never let later rounding move it back.
    var next = Int(rest.rounded())
    if abs(next) > abs(remaining) { next = remaining }
    if !started, let first = impulses.first, time > first.start {
      if next == remaining { next -= remaining.signum() }
      started = true
    }
    if next == 0 { impulses.removeAll(keepingCapacity: true) }
    else if expired > 0 { impulses.removeFirst(expired) }
    defer { remaining = next }
    return remaining - next
  }
}
struct WheelDestination: Equatable {
  let window: Int
  let foreground: pid_t?
  @MainActor static func current() -> Self? {
    let number = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
    guard number > 0 else { return nil }
    return Self(
      window: number, foreground: NSWorkspace.shared.frontmostApplication?.processIdentifier)
  }
}
// Slow mouse ticks can carry a fractional line or just a point delta.
// Share the minimum travel across a burst of encoder samples.
struct WheelTravel {
  private var last: Double?
  private var direction = 0
  private var credit = 0.0

  mutating func distance(_ delta: Int, event: CGEvent, multiplier: Int,
                         tuning: WheelTuning, at time: Double) -> Int {
    guard tuning.minimum == 0, tuning.gain == 100, delta != 0,
          event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else { return delta }
    let pixels = abs(delta) / multiplier
    let fixed = abs(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1))
    let full = event.getIntegerValueField(.scrollWheelEventDeltaAxis1) != 0
      && (fixed == 0 || fixed >= 1)
    if let last, direction == delta.signum() {
      credit = min(60, credit + max(0, time - last) * 600)
    } else {
      credit = 60
    }
    last = time
    direction = delta.signum()
    let travel = full ? min(4096, 91 + max(0, pixels - 34)) : max(pixels, Int(credit))
    credit = max(0, credit - Double(travel))
    return direction * travel * multiplier
  }
}

struct WheelBuffer {
  private var travel = WheelTravel()
  private var x = WheelMotion(), y = WheelMotion()
  private var singleAxisX: Bool?
  private var destination: WheelDestination?
  var active: Bool { x.remaining != 0 || y.remaining != 0 }
  mutating func add(x dx: Int, y dy: Int, target: WheelDestination, at time: Double,
                    mouse: CGEvent? = nil, multiplier: Int = 1, tuning: WheelTuning = WheelTuning()) {
    if destination != target {
      self = Self()
      destination = target
    }
    // A horizontal thumb wheel and a vertical wheel are separate controls.
    // A deliberate switch should not turn into diagonal drift. Leave true
    // mixed-axis input alone, including its independent reversal semantics.
    if dx != 0 || dy != 0 {
      let axis: Bool? = dx != 0 && dy != 0 ? nil : dx != 0
      if let axis, let previous = singleAxisX, axis != previous {
        if axis { y = WheelMotion(); travel = WheelTravel() }
        else { x = WheelMotion() }
      }
      singleAxisX = axis
    }
    x.add(dx, at: time)
    let distance = mouse.map {
      let stamp = $0.timestamp
      guard tuning.minimum == 0,
            $0.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else { return dy }
      let normalized = travel.distance(dy, event: $0, multiplier: multiplier, tuning: WheelTuning(),
                                       at: stamp == 0 ? time : Double(stamp) * 1e-9)
      return tuning.distance(normalized / multiplier) * multiplier
    } ?? dy
    y.add(distance, at: time)
  }
  mutating func take(
    target: WheelDestination?, at time: Double, feel: WheelFeel, tuning: WheelTuning = WheelTuning()
  ) -> (
    x: Int, y: Int
  ) {
    guard let target, destination == target else {
      self = Self()
      return (0, 0)
    }
    return (
      x.take(at: time, feel: feel, tuning: tuning), y.take(at: time, feel: feel, tuning: tuning)
    )
  }
}
