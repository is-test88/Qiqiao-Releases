import CoreGraphics
import Testing

@testable import Qiqiao

private func wheelSample(x: Int64, y: Int64) throws -> CGEvent {
  let event = try #require(
    CGEvent(
      scrollWheelEvent2Source: nil, units: .line,
      wheelCount: 2, wheel1: Int32(y.signum()), wheel2: Int32(x.signum()), wheel3: 0))
  event.flags = []
  event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
  event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: y)
  event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: x)
  return event
}

@Test func smoothTuningPreservesDefaultsAndBounds() {
  let original = WheelTuning()
  for pixels in [-4096, -25, -1, 0, 1, 25, 4096] {
    #expect(original.distance(pixels) == pixels)
  }
  let tuning = WheelTuning(minimum: 8, gain: 150)
  #expect(tuning.distance(0) == 0)
  #expect(tuning.distance(-2) == -8)
  #expect(tuning.distance(15) == 23)
  #expect(tuning.distance(-15) == -23)
  #expect(WheelTuning(minimum: 16, gain: 50).distance(30) == 16)
  #expect(WheelTuning(gain: 50).distance(-1) == -1)
  #expect(WheelTuning(gain: .max).distance(.min) == -10240)
}

@Test func smoothDurationChangesEnvelopeAndConservesBothAxes() {
  for feel in WheelFeel.allCases {
    for percent in [50, 100, 250] {
      let tuning = WheelTuning(minimum: 16, gain: 150, durationPercent: percent)
      let duration = Double(tuning.milliseconds(feel)) / 1000
      let target = WheelDestination(window: 1, foreground: 2)
      var buffer = WheelBuffer()
      buffer.add(x: tuning.distance(2), y: tuning.distance(-40), target: target, at: 0)
      let first = buffer.take(target: target, at: duration / 2, feel: feel, tuning: tuning)
      let halfway: (Int, Int) = switch feel {
      case .gentle: (9, -32)
      case .standard: (10, -38)
      case .quick: (12, -44)
      }
      #expect(first.x == halfway.0 && first.y == halfway.1)
      let last = buffer.take(target: target, at: duration, feel: feel, tuning: tuning)
      #expect(last.x + first.x == 16 && last.y + first.y == -60)
      #expect(!buffer.active)
    }
  }
  #expect(WheelTuning().milliseconds(.standard) == 320)
  #expect(WheelTuning(durationPercent: 250).milliseconds(.gentle) == 1225)
  #expect(WheelTuning(durationPercent: 50).milliseconds(.quick) == 85)
}

@Test func multipleWheelAxesReverseAndSmoothIndependently() throws {
  let tuning = WheelTuning(minimum: 8, gain: 150)
  for horizontal in [false, true] {
    let event = try wheelSample(x: horizontal ? -4 : 0, y: horizontal ? 0 : 20)
    Wheel.reverse(event, vertical: !horizontal, horizontal: horizontal)
    let d = try #require(tuning.displacement(event, smoothX: horizontal, smoothY: !horizontal))
    #expect(d.x == (horizontal ? 8 : 0))
    #expect(d.y == (horizontal ? 0 : -30))
    #expect(tuning.displacement(event, smoothX: !horizontal, smoothY: horizontal) == nil)
  }
  let both = try wheelSample(x: 4, y: -20)
  Wheel.reverse(both, vertical: true, horizontal: false)
  #expect(tuning.displacement(both, smoothX: true, smoothY: false) == nil)
  #expect(tuning.displacement(both, smoothX: false, smoothY: true) == nil)
  let d = try #require(tuning.displacement(both, smoothX: true, smoothY: true))
  #expect(d.x == 8 && d.y == 30)
  both.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: 0)
  #expect(tuning.displacement(both, smoothX: true, smoothY: true) == nil)
  let extreme = try wheelSample(x: 4097, y: 3)
  #expect(tuning.displacement(extreme, smoothX: true, smoothY: true) == nil)
}

@Test @MainActor func trackpadPhasesAndForeignEventsBypassProcessing() throws {
  let wheel = Wheel(canPost: {
    Issue.record("不应检查发送权限")
    return false
  })
  wheel.smoothY = true
  wheel.smoothX = true
  wheel.horizontal = true
  for field: CGEventField in [
    .scrollWheelEventIsContinuous, .scrollWheelEventMomentumPhase,
    .scrollWheelEventScrollPhase, .scrollWheelEventDeltaAxis3, .scrollWheelEventFixedPtDeltaAxis3,
    .scrollWheelEventPointDeltaAxis3, .eventSourceUnixProcessID,
  ] {
    let event = try wheelSample(x: -4, y: 20)
    event.setIntegerValueField(field, value: 1)
    #expect(!wheel.handle(event))
    #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 20)
    #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == -4)
    #expect(wheel.recovery == nil)
  }
}

@Test func reversalPreservesAllUnitsOfEachAxis() throws {
  let axes: [[CGEventField]] = [
    [
      .scrollWheelEventDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1,
      .scrollWheelEventPointDeltaAxis1,
    ],
    [
      .scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2,
      .scrollWheelEventPointDeltaAxis2,
    ],
  ]
  for vertical in [false, true] {
    for horizontal in [false, true] {
      let event = try wheelSample(x: -4, y: 20)
      event.setIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 98304)
      event.setIntegerValueField(.scrollWheelEventFixedPtDeltaAxis2, value: -81920)
      let original = axes.map { fields in fields.map { event.getIntegerValueField($0) } }
      Wheel.reverse(event, vertical: vertical, horizontal: horizontal)
      for (index, reverse) in [vertical, horizontal].enumerated() {
        let result = axes[index].map { event.getIntegerValueField($0) }
        let expected = original[index].map { reverse ? -$0 : $0 }
        #expect(result == expected)
      }
    }
  }
}

@Test func fullNotchesAndSlowFractionalMouseTicks() throws {
  let event = try wheelSample(x: 0, y: -10)
  event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -1)
  let tuning = WheelTuning()
  var travel = WheelTravel()
  #expect(travel.distance(-10, event: event, multiplier: 1, tuning: tuning, at: 0) == -91)
  #expect(travel.distance(20, event: event, multiplier: 2, tuning: tuning, at: 0.01) == 182)
  #expect(travel.distance(13, event: event, multiplier: 1, tuning: WheelTuning(gain: 125), at: 0.02) == 13)
  event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -0.25)
  #expect(travel.distance(-3, event: event, multiplier: 1, tuning: tuning, at: 0.03) == -60)
  event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0)
  event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -0.25)
  #expect(travel.distance(-3, event: event, multiplier: 1, tuning: tuning, at: 0.25) == -60)
  #expect(travel.distance(-6, event: event, multiplier: 2, tuning: tuning, at: 0.5) == -120)
  #expect(travel.distance(-3, event: event, multiplier: 1, tuning: WheelTuning(minimum: 3), at: 1) == -3)
}

@Test func tinyMouseSamplesShareTravelWithoutAmplifyingEveryPacket() throws {
  let event = try wheelSample(x: 0, y: 1)
  event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0.1)
  let target = WheelDestination(window: 1, foreground: 2)
  for feel in WheelFeel.allCases {
    var buffer = WheelBuffer()
    for i in 0..<50 {
      event.timestamp = UInt64(i + 1) * 2_000_000
      buffer.add(x: 0, y: 1, target: target, at: Double(i) / 500, mouse: event)
    }
    let burst = buffer.take(target: target, at: 1, feel: feel)
    #expect((109...120).contains(burst.y))
    buffer.add(x: 0, y: 3, target: target, at: 2)
    #expect(buffer.take(target: target, at: 3, feel: feel).y == 3)
  }
}

@Test func burstBetweenFramesMovesBeforeLastNotchFinishes() {
  var m = WheelMotion()
  for i in 0...8 { m.add(20, at: Double(i) * 0.002) }
  let first = m.take(at: 0.016, feel: .standard)
  #expect(first > 0)
  #expect(first + m.take(at: 0.34, feel: .standard) == 180)
}

@Test func wheelBurstKeepsVelocityAndDistanceAtBothRefreshRates() {
  for hz in [60, 120] {
    var distances: [Int] = []
    for feel in WheelFeel.allCases {
      var m = WheelMotion()
      var sum = 0
      for frame in 0...hz {
        let t = Double(frame) / Double(hz)
        if frame % (hz / 10) == 0 && t < 0.5 { m.add(91, at: t) }
        let step = m.take(at: t, feel: feel)
        #expect(step >= 0)
        sum += step
        if frame == hz / 10 { distances.append(sum) }
        if t >= 0.1 && t <= 0.5 { #expect(step > 0) }
      }
      #expect(sum == 455 && m.remaining == 0)
    }
    #expect(distances[0] + 15 < distances[1])
    #expect(distances[1] + 25 < distances[2])
  }
}

@Test func slowMouseLineFallbackAndDelayedDelivery() throws {
  let event = try wheelSample(x: 0, y: -1)
  event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 0)
  let mode = WheelMode(x: false, y: true)
  let tuning = WheelTuning()
  #expect(mode.displacement(event, tuning: tuning, horizontal: false, vertical: true) == nil)
  event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0)
  event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -0.1)
  #expect(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) < 0)
  let delta = try #require(mode.displacement(event, tuning: tuning, horizontal: false,
                                             vertical: true, recoverLines: true))
  #expect(delta.y == 1)
  var buffer = WheelBuffer()
  let target = WheelDestination(window: 1, foreground: 2)
  for stamp: UInt64 in [100_000_000, 350_000_000] {
    event.timestamp = stamp
    buffer.add(x: 0, y: delta.y, target: target, at: 1, mouse: event)
  }
  #expect(buffer.take(target: target, at: 2, feel: .standard).y == 120)
  event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: 1)
  #expect(mode.displacement(event, tuning: tuning, horizontal: false, vertical: true, recoverLines: true) == nil)
}

@Test func speedScalesRecoveredMouseTravelOnce() throws {
  let event = try wheelSample(x: 0, y: -3)
  let target = WheelDestination(window: 1, foreground: 2)
  for (gain, slow, full) in [(50, 30, 46), (100, 60, 91), (125, 75, 114), (250, 150, 228)] {
    for (fraction, expected) in [(0.25, slow), (1.0, full)] {
      event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -fraction)
      let tuning = WheelTuning(gain: gain)
      let mode = WheelMode(x: false, y: true)
      let delta = try #require(mode.displacement(event, tuning: tuning, horizontal: false,
        vertical: false, recoverLines: true))
      var buffer = WheelBuffer()
      buffer.add(x: 0, y: delta.y, target: target, at: 0, mouse: event, tuning: tuning)
      #expect(buffer.take(target: target, at: 2, feel: .standard, tuning: tuning).y == -expected)
    }
  }
}
