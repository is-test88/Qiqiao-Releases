import CoreGraphics
import Dispatch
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

@Test func smoothWheelPulseUsesCurrentTimeWithoutChangingAxes() throws {
  let start = DispatchTime.now().uptimeNanoseconds
  let event = try #require(PixelScrollEvent.make(vertical: -32, horizontal: 16))
  #expect((start...DispatchTime.now().uptimeNanoseconds).contains(event.timestamp))
  #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -32)
  #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == 16)
  #expect(event.getIntegerValueField(.scrollWheelEventScrollPhase) == 0)
  #expect(event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0)
}
