import CoreGraphics
import Testing

@testable import Qiqiao

@MainActor @Test func wheelRefusalRemainsVisibleUntilRetryOrReset() {
  let wheel = Wheel()
  wheel.damagedPreset = true
  let damaged = wheel.start()
  #expect(!wheel.enabled && wheel.recovery == damaged)
  wheel.damagedPreset = false
  wheel.editingDevices = true
  let editing = wheel.start()
  #expect(editing != damaged && wheel.recovery == editing)
  wheel.foregroundChanged()
  wheel.deviceProfiles = ["usb-0001-0002": WheelProfile()]
  wheel.suspendForSessionChange()
  wheel.yieldToMouseTool()
  #expect(!wheel.editingDevices)
  #expect(wheel.recovery == editing && wheel.trial.remaining == 0)
  wheel.stop()
  #expect(wheel.recovery == nil)
}

@Test func smoothConservesDistance() {
  for feel in WheelFeel.allCases {
    var motion = WheelMotion()
    var total = 0
    for i in 0...100 {
      let time = Double(i) / 120
      if i < 30 { motion.add(-13, at: time) }
      total += motion.take(at: time, feel: feel)
    }
    #expect(total == -390)
    #expect(motion.remaining == 0)
  }
}
@Test func wheelStopsAtWindowAndDirectionChange() {
  var buffer = WheelBuffer()
  let target = WheelDestination(window: 3, foreground: 7)
  buffer.add(x: 300, y: 42, target: target, at: 0)
  buffer.add(x: -20, y: 0, target: target, at: 0.01)
  let d = buffer.take(target: target, at: 0.3, feel: .quick)
  #expect(d.x == -20 && d.y == 42)
  buffer.add(x: 0, y: 120, target: target, at: 1)
  #expect(
    buffer.take(target: WheelDestination(window: 4, foreground: 7), at: 2, feel: .standard).y == 0)
  #expect(!buffer.active)
}
@Test func wheelIgnoresTaggedAndModifiedInput() throws {
  let e = try #require(
    CGEvent(
      scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 2, wheel2: 4, wheel3: 0))
  e.flags = []
  Wheel.reverse(e, vertical: false, horizontal: true)
  #expect(e.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 2)
  #expect(e.getIntegerValueField(.scrollWheelEventDeltaAxis2) == -4)
  e.flags = [.maskCommand]
  #expect(!Wheel.eligible(e))
  e.flags = []
  e.setIntegerValueField(.eventSourceUserData, value: Wheel.tag)
  #expect(!Wheel.eligible(e))
}

@MainActor @Test func deniedSmoothPassesOriginalWheelThrough() throws {
  var checks = 0
  let wheel = Wheel(canPost: {
    checks += 1
    return false
  })
  let event = try #require(
    CGEvent(
      scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 3, wheel2: 0, wheel3: 0))
  event.flags = []
  event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
  wheel.smoothY = true
  #expect(!wheel.handle(event))
  #expect(event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 3)
  #expect(!wheel.enabled && wheel.recovery != nil)
  wheel.stop()
  #expect(wheel.recovery == nil)
  wheel.smoothY = false
  #expect(!wheel.handle(event))
  #expect(event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -3)
  #expect(checks == 1)
}

@Test func inputChangesOnlySkipUnrelatedKnownApplications() {
  #expect(!InputConflict.needsRecheck(bundle: "com.apple.finder", name: "Finder"))
  #expect(InputConflict.needsRecheck(bundle: nil, name: "Finder"))
  #expect(InputConflict.needsRecheck(bundle: "", name: nil))
  #if !QIQIAO_STORE
    #expect(InputConflict.needsRecheck(bundle: "local.example", name: nil))
    #expect(InputConflict.needsRecheck(bundle: "org.openlogi.agent", name: "Agent"))
    #expect(InputConflict.needsRecheck(bundle: "local.example", name: "OpenLogi Helper"))
  #endif
}

@MainActor @Test func wheelConflictWaitsOnlyForRetainedEnhancementAndRespectsOptOut() throws {
  let wheel = Wheel(conflictingMouseTool: { true })
  wheel.resumeOnLaunch = true
  _ = wheel.start(trialOnly: false)
  #expect(!wheel.enabled && wheel.waitingForMouseTool && wheel.enhancementRequested)
  wheel.reconcileMouseTool()
  #expect(wheel.waitingForMouseTool)
  wheel.disableEnhancement()
  #expect(!wheel.waitingForMouseTool && !wheel.enhancementRequested)
  _ = wheel.start()
  #expect(!wheel.waitingForMouseTool && wheel.trial.remaining == 0)
  #expect(!wheel.resumeOnLaunch)
}

@MainActor @Test func wheelContinuousPhysicalTicksReverseWithoutSmoothingGestures() throws {
  let wheel = Wheel(canPost: { Issue.record("Unexpected output"); return false })
  wheel.smoothY = true
  for (phase, momentum, pid, reversed) in [(0,0,0,true), (2,0,0,false), (0,1,0,false), (0,0,1,false)] {
    let e = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line,
      wheelCount: 1, wheel1: 2, wheel2: 0, wheel3: 0))
    e.flags = []
    e.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(pid))
    e.setIntegerValueField(.eventSourceStateID, value: Int64(CGEventSourceStateID.hidSystemState.rawValue))
    e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
    e.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase))
    e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum))
    e.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 27)
    #expect(!wheel.handle(e))
    #expect(e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == (reversed ? -27 : 27))
    #expect(!wheel.pendingMotion)
  }
}

@MainActor @Test func wheelSubLineContinuousHighResTicksReverseSingleAxisOnly() throws {
  let wheel = Wheel(canPost: { Issue.record("Unexpected output"); return false })
  wheel.smoothY = true
  // Sub-line tick: integer line delta rounds to 0, while fixed-point and pixel deltas are non-zero.
  let fine = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
    wheelCount: 2, wheel1: 6, wheel2: 0, wheel3: 0))
  fine.flags = []
  fine.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
  fine.setIntegerValueField(.eventSourceStateID, value: Int64(CGEventSourceStateID.hidSystemState.rawValue))
  fine.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
  fine.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0)
  fine.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0.25)
  fine.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 6)
  #expect(!wheel.handle(fine))
  #expect(fine.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 0)
  #expect(fine.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) == -0.25)
  #expect(fine.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -6)
  #expect(!wheel.pendingMotion)

  // Diagonal continuous swipe (both axes non-zero) must still be ignored.
  let diagonal = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
    wheelCount: 2, wheel1: 6, wheel2: 2, wheel3: 0))
  diagonal.flags = []
  diagonal.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
  diagonal.setIntegerValueField(.eventSourceStateID, value: Int64(CGEventSourceStateID.hidSystemState.rawValue))
  diagonal.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
  diagonal.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0)
  diagonal.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 6)
  diagonal.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: 2)
  #expect(!wheel.handle(diagonal))
  #expect(diagonal.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 6)
  #expect(diagonal.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == 2)
}
