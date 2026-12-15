import Foundation

// One instance per verified drag. The caller supplies AppKit points and a
// monotonic clock, including stationary samples while Shift is held.
struct ShelfGesture {
  enum Trigger: Equatable { case shake, shift }

  private var fired = false
  private var lastTime: TimeInterval?
  private var shiftStart: TimeInterval?
  private var motion: Motion?

  mutating func sample(
    point: CGPoint, time: TimeInterval, shiftOnly: Bool, sensitivity: Int,
    allowShift: Bool, allowShake: Bool
  ) -> Trigger? {
    guard !fired else { return nil }
    guard time.isFinite, point.x.isFinite, point.y.isFinite else {
      self = Self()
      return nil
    }
    if let lastTime, time < lastTime || time - lastTime > 0.18 {
      shiftStart = nil
      motion = nil
    }
    lastTime = time
    if shiftOnly && allowShift {
      motion = nil
      if shiftStart == nil { shiftStart = time }
      guard let shiftStart, time >= shiftStart + 0.12 else { return nil }
      fired = true
      return .shift
    }
    shiftStart = nil
    guard allowShake else {
      motion = nil
      return nil
    }
    let distance: CGFloat =
      switch sensitivity {
      case 0: 46
      case 2: 14
      default: 24
      }
    let sample = Sample(point: point, time: time)
    guard var trace = motion, trace.distance == distance else {
      motion = Motion(sample, distance: distance)
      return nil
    }
    fired = trace.advance(sample)
    motion = trace
    return fired ? .shake : nil
  }

  private struct Sample {
    let point: CGPoint
    let time: TimeInterval
  }

  // Keep only the current stroke's origin and furthest tip. Small corrections
  // do not move the tip, so a reversal can span many high-frequency samples.
  private struct Motion {
    let distance: CGFloat
    let began: TimeInterval
    var origin: Sample
    var tip: Sample
    var strokes = 0

    init(_ start: Sample, distance: CGFloat) {
      self.distance = distance
      began = start.time
      origin = start
      tip = start
    }

    mutating func advance(_ sample: Sample) -> Bool {
      let dx = sample.point.x - tip.point.x
      let dy = sample.point.y - tip.point.y
      let travel = hypot(dx, dy)
      guard sample.time - tip.time <= 0.24,
        travel <= 320
      else {
        self = Motion(sample, distance: distance)
        return false
      }
      // A shake can start at any point during a long drag. Keep the last
      // extremum when the old trace ages out, including a turn on this sample.
      if sample.time - began > 0.60 {
        self = Motion(tip, distance: distance)
      }
      if strokes == 0 {
        if travel >= distance {
          tip = sample
          strokes = 1
        }
        return false
      }

      let x = tip.point.x - origin.point.x
      let y = tip.point.y - origin.point.y
      let dot = x * dx + y * dy
      if dot > 0 {
        tip = sample
        return false
      }
      guard travel >= distance else { return false }
      // Two turns of at least ~139 degrees reject corners and ordinary arcs.
      if dot > -0.75 * hypot(x, y) * travel {
        self = Motion(tip, distance: distance)
      }
      origin = tip
      tip = sample
      strokes += 1
      return strokes >= 3 && sample.time - began >= 0.075
    }
  }
}
