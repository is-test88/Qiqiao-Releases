import CoreGraphics
import Testing

@testable import Qiqiao

@MainActor private final class MouseButtonFixture {
  var calls: [Int] = []
  var interruptions = 0
  var accepted = Set([2, 4, 31])
  lazy var session = MouseButtonPairing(
    perform: { [unowned self] key in
      calls.append(key)
      return accepted.contains(key)
    },
    interrupted: { [unowned self] in interruptions += 1 })

  func send(
    _ type: CGEventType, _ button: Int64 = 2, flags: CGEventFlags = [],
    pid: Int64 = 0, tag: Int64 = 0, subtype: Int64 = 0
  ) -> Bool {
    session.consume(type, button: button, flags: flags, pid: pid, tag: tag, subtype: subtype)
  }
}

@MainActor @Test func mouseButtonPairsConcurrentPressesAndUsesOriginalDecision() {
  let f = MouseButtonFixture()
  #expect(!f.send(.otherMouseDragged))
  #expect(!f.send(.otherMouseUp))
  #expect(f.send(.otherMouseDown))
  #expect(!f.send(.otherMouseDown, 3))
  #expect(f.send(.otherMouseDown, 31))
  f.accepted = [3]
  #expect(f.send(.otherMouseDown, flags: .maskCommand))
  #expect(!f.send(.otherMouseDown, 3))
  #expect(!f.send(.otherMouseDragged, 3))
  #expect(f.send(.otherMouseDragged, 31, flags: .maskAlternate))
  #expect(f.send(.otherMouseUp, 31, flags: .maskShift))
  #expect(!f.send(.otherMouseUp, 31))
  #expect(!f.send(.otherMouseUp, 3))
  #expect(f.send(.otherMouseDragged))
  #expect(f.send(.otherMouseUp))
  #expect(f.calls == [2, 3, 31])
  #expect(f.send(.otherMouseDown, 3))
  #expect(f.send(.otherMouseUp, 3))
  #expect(f.calls == [2, 3, 31, 3])
}

@MainActor @Test func mouseButtonPassesModifiedPressUntilPhysicalRelease() {
  let f = MouseButtonFixture()
  let flags: [CGEventFlags] = [
    .maskShift, .maskAlternate, .maskCommand, .maskControl, .maskSecondaryFn,
    .maskAlphaShift, .maskNumericPad, .maskHelp, [.maskCommand, .maskShift],
  ]
  for flag in flags {
    #expect(!f.send(.otherMouseDown, flags: flag))
    #expect(!f.send(.otherMouseDown))
    #expect(!f.send(.otherMouseDragged))
    #expect(!f.send(.otherMouseUp))
  }
  #expect(f.calls.isEmpty)
  #expect(f.send(.otherMouseDown, flags: .maskNonCoalesced))
  #expect(f.send(.otherMouseUp))
  #expect(f.calls == [2])
}

@MainActor @Test func mouseButtonRejectsPostedTabletAndUnrelatedEventsWithoutBreakingPair() {
  let f = MouseButtonFixture()
  for key in [Int64.min, -1, 0, 1, 32, Int64.max] {
    #expect(!f.send(.otherMouseDown, key))
    #expect(!f.send(.otherMouseUp, key))
  }
  for type in [CGEventType.leftMouseDown, .rightMouseDown, .mouseMoved, .scrollWheel, .keyDown] {
    #expect(!f.send(type))
  }
  #expect(!f.send(.otherMouseDown, pid: 1234))
  #expect(!f.send(.otherMouseDown, pid: -1))
  #expect(!f.send(.otherMouseDown, tag: 1))
  #expect(!f.send(.otherMouseDown, subtype: 1))
  #expect(f.calls.isEmpty)
  #expect(f.send(.otherMouseDown))
  for type in [CGEventType.otherMouseDown, .otherMouseDragged, .otherMouseUp] {
    #expect(!f.send(type, pid: 1234))
    #expect(!f.send(type, tag: -1))
    #expect(!f.send(type, subtype: 2))
  }
  #expect(f.send(.otherMouseUp))
  #expect(f.calls == [2])
  #expect(f.interruptions == 0)
}

@MainActor @Test func mouseButtonInterruptionsStopEachSessionExactlyOnce() {
  for reason in [CGEventType.tapDisabledByUserInput, .tapDisabledByTimeout] {
    let f = MouseButtonFixture()
    #expect(f.send(.otherMouseDown))
    #expect(!f.send(reason, pid: 42, tag: 7))
    #expect(!f.send(reason))
    #expect(f.interruptions == 1)
    #expect(!f.send(.otherMouseDragged))
    #expect(!f.send(.otherMouseUp))
    #expect(!f.send(.otherMouseDown, 4))
    #expect(f.calls == [2])
  }
  let f = MouseButtonFixture()
  #expect(f.send(.otherMouseDown))
  f.session.stop()
  f.session.stop()
  #expect(!f.send(.tapDisabledByTimeout))
  #expect(!f.send(.otherMouseUp))
  #expect(f.interruptions == 0)
}
