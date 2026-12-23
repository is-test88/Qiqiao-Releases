import CoreGraphics
import Dispatch
import Darwin
import Foundation
import Testing

@testable import Qiqiao

@Test func autoScrollWaitsForProgress() {
  var driver = ScrollDriver()
  #expect(driver.next(moved: false) == .advance)
  #expect(driver.next(moved: false) == .wait)
  #expect(driver.next(moved: true) == .advance)
  #expect(driver.next(moved: false) == .wait)
  #expect(driver.next(moved: false) == .wait)
  #expect(driver.next(moved: false) == .stop)
}
@Test func boundedScrollEvent() throws {
  let point = CGPoint(x: -540, y: 305)
  let start = DispatchTime.now().uptimeNanoseconds
  let event = try #require(ScrollDriver.event(center: point, height: 2000))
  #expect((start...DispatchTime.now().uptimeNanoseconds).contains(event.timestamp))
  #expect(event.location == point)
  #expect(event.getIntegerValueField(.eventSourceUserData) == ScrollDriver.tag)
  #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -240)
  #expect(event.flags.isEmpty)
}

@Test func automaticScrollMakesOneTargetedLineProbeAndNeverEscalates() throws {
  var driver = ScrollDriver()
  #expect(driver.next(moved: false) == .advance && !driver.lineMode)
  #expect(driver.next(moved: false) == .wait)
  #expect(driver.next(moved: false) == .advance && driver.lineMode)
  #expect(driver.next(moved: false) == .wait)
  #expect(driver.next(moved: false) == .wait)
  #expect(driver.next(moved: false) == .stop)
  let center = CGPoint(x: -230, y: 240)
  let target = ScrollTarget(pid: 181, window: 201, bounds: CGRect(x: -300, y: 120, width: 200, height: 400))
  #expect(ScrollDriver.event(center: .zero, height: 640, target: target) == nil)
  for up in [true, false] {
    let event = try #require(ScrollDriver.event(center: center, height: 640, upward: up,
      target: target, lineMode: driver.lineMode))
    #expect(event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0)
    #expect(event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == (up ? 1 : -1))
    #expect(event.getIntegerValueField(.eventTargetUnixProcessID) == Int64(target.pid))
    #expect(event.location == center && event.flags.isEmpty)
    #expect(event.getIntegerValueField(.eventSourceUserData) == ScrollDriver.tag)
  }
}

@Test func scrollTargetFollowsTheActualHitBeneathPassiveSystemLayers() {
  let center = CGPoint(x: -230, y: 240)
  let bounds = CGRect(x: -500, y: 0, width: 450, height: 700)
  func row(_ pid: pid_t, _ number: CGWindowID, _ layer: Int = 0) -> [String: Any] {
    [kCGWindowBounds as String: bounds.dictionaryRepresentation,
     kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer,
     kCGWindowAlpha as String: 1.0, kCGWindowNumber as String: number, kCGWindowIsOnscreen as String: true]
  }
  let owner = getpid()
  let underneath = row(owner + 1, 103)
  let expected = ScrollTarget(pid: owner + 1, window: 103, bounds: bounds)
  let visible = [row(owner + 2, 100, 2147483631), row(owner + 3, 101, 20), row(owner, 102, 1000), underneath]
  #expect(ScrollTarget.resolve(at: center, hit: 103, in: visible) == expected)
  for hit: CGWindowID in [0, 100, 101, 102, 104] {
    #expect(ScrollTarget.resolve(at: center, hit: hit, in: visible) == nil)
  }
  #expect(ScrollTarget.resolve(at: center, hit: 103, in: [row(owner, 103)]) == nil)
  #expect(ScrollTarget.resolve(at: .zero, hit: 103, in: visible) == nil)
  var disappeared = underneath
  disappeared[kCGWindowIsOnscreen as String] = false
  #expect(ScrollTarget.resolve(at: center, hit: 103, in: [disappeared]) == nil)
}

@Test func smoothWheelPulseUsesCurrentTimeWithoutChangingAxes() throws {
  let start = DispatchTime.now().uptimeNanoseconds
  let event = try #require(PixelScrollEvent.make(vertical: -32, horizontal: 16))
  #expect((start...DispatchTime.now().uptimeNanoseconds).contains(event.timestamp))
  #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -32)
  #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == 16)
  #expect(event.getIntegerValueField(.scrollWheelEventScrollPhase) == 0)
  #expect(event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0)
}
