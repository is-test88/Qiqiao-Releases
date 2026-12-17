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

// One critically damped system per axis. Distances are CGEvent point deltas,
// never backing pixels. A notch shifts the destination without jumping velocity.
struct WheelMotion {
  private(set) var remaining = 0
  private var residual = 0.0
  private var velocity = 0.0
  private var lastTime = 0.0
  private var lastInput = 0.0
  private var started = false

  private mutating func advance(to time: Double, feel: WheelFeel, tuning: WheelTuning) {
    guard time > lastTime else { return }
    let duration = Double(tuning.milliseconds(feel)) / 1000
    let end = lastInput + duration
    guard time < end else {
      residual = 0
      velocity = 0
      lastTime = time
      return
    }
    // A fixed terminal cubic reaches zero distance AND velocity at the
    // configured deadline, without dumping the remaining points in one frame.
    let boundary = lastInput + duration * 0.6
    if lastTime < boundary {
      let until = min(time, boundary)
      spring(dt: until - lastTime, duration: duration, feel: feel)
      lastTime = until
    }
    if time > lastTime {
      let span = end - lastTime
      let t = (time - lastTime) / span
      let u = 1 - t
      let r = residual
      residual = u * u * ((1 + 2 * t) * r - velocity * span * t)
      velocity = u * ((1 - 3 * t) * velocity + 6 * t * r / span)
      lastTime = time
    }
  }

  private mutating func spring(dt: Double, duration: Double, feel: WheelFeel) {
    let decay: Double = switch feel {
    case .gentle: 5.4
    case .standard: 5.8
    case .quick: 6.2
    }
    // Exact solution of r'' + 2ωr' + ω²r = 0, with velocity = -r'.
    // Use elapsed seconds even when the display changes refresh rate mid-scroll.
    let omega = decay / duration
    let factor = exp(-omega * dt)
    // A tiny new tick can interrupt the final cubic. Bound the carried
    // velocity to the no-overshoot solution after that interruption.
    if abs(velocity) > abs(omega * residual) { velocity = omega * residual }
    let slope = omega * residual - velocity
    residual = (residual + slope * dt) * factor
    velocity = (velocity + omega * slope * dt) * factor
  }

  mutating func add(_ points: Int, at time: Double, feel: WheelFeel = .standard,
                    tuning: WheelTuning = WheelTuning()) {
    guard points != 0 else { return }
    if remaining.signum() != points.signum() {
      self = Self()
      lastTime = time
    } else {
      advance(to: time, feel: feel, tuning: tuning)
    }
    lastInput = lastTime
    residual += Double(points)
    remaining += points
  }

  mutating func take(at time: Double, feel: WheelFeel, tuning: WheelTuning = WheelTuning()) -> Int {
    guard remaining != 0 else { return 0 }
    advance(to: time, feel: feel, tuning: tuning)
    // Round only at dispatch. Borrow the first point from the total for tiny
    // ticks, and never undo that advance on a later frame.
    var next = Int(residual.rounded())
    if abs(next) > abs(remaining) { next = remaining }
    if !started, time > lastInput || next != remaining {
      if next == remaining { next -= remaining.signum() }
      started = true
    }
    defer { remaining = next }
    return remaining - next
  }
}

// Keep a short main-thread stall from turning into a single large scroll event.
// The display clock only runs during a gesture. Never queue missed frames.
struct WheelClock {
  private var previous: Double?
  private var elapsed = 0.0
  mutating func sample(_ now: Double) -> Double {
    if let previous { elapsed += min(0.05, max(0, now - previous)) }
    previous = max(previous ?? now, now)
    return elapsed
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
                    mouse: CGEvent? = nil, multiplier: Int = 1, tuning: WheelTuning = WheelTuning(),
                    feel: WheelFeel = .standard) {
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
    x.add(dx, at: time, feel: feel, tuning: tuning)
    let distance = mouse.map {
      let stamp = $0.timestamp
      guard tuning.minimum == 0,
            $0.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else { return dy }
      let normalized = travel.distance(dy, event: $0, multiplier: multiplier, tuning: WheelTuning(),
                                       at: stamp == 0 ? time : Double(stamp) * 1e-9)
      return tuning.distance(normalized / multiplier) * multiplier
    } ?? dy
    y.add(distance, at: time, feel: feel, tuning: tuning)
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
