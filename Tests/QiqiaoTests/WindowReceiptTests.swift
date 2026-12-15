import Foundation
import Testing

@testable import Qiqiao

@MainActor private final class WindowProbe {
  var states: [Bool?]
  var accepts = true
  var requests = 0
  var waits: [Duration] = []
  var instant = ContinuousClock.now

  init(_ states: [Bool?]) { self.states = states }

  func run(hidden: Bool = true) async -> WindowReceipt {
    await WindowReceipt.perform(
      hidden: hidden,
      current: {
        self.states.count > 1 ? self.states.removeFirst() : self.states.first ?? nil
      },
      request: {
        self.requests += 1
        return self.accepts
      }, now: { self.instant },
      wait: { duration in
        self.waits.append(duration)
        self.instant += duration
      })
  }
}

@MainActor @Test func windowReceiptPreflightSkipsMissingAndUnnecessaryRequests() async {
  let stale = WindowProbe([nil])
  let missing = await stale.run()
  #expect(missing == .stale)
  #expect(stale.requests == 0)
  let visible = WindowProbe([false])
  let unchanged = await visible.run(hidden: false)
  #expect(unchanged == .already)
  #expect(visible.requests == 0)
}

@MainActor @Test func windowReceiptRequiresConsecutiveSamplesInBothDirections() async {
  for hidden in [true, false] {
    let probe = WindowProbe([!hidden, hidden, !hidden, hidden, hidden])
    let result = await probe.run(hidden: hidden)
    #expect(result == .confirmed)
    #expect(probe.requests == 1)
    #expect(probe.waits == Array(repeating: Duration.milliseconds(50), count: 4))
    #expect(result.message(hidden: hidden) == (hidden ? "已隐藏应用" : "已取消隐藏应用"))
  }
}

@MainActor @Test func windowReceiptDistinguishesRejectionAndDisappearance() async {
  let denied = WindowProbe([false])
  denied.accepts = false
  let failure = await denied.run()
  #expect(failure == .denied)
  #expect(denied.requests == 1 && denied.waits.isEmpty)
  let gone = WindowProbe([false, true, nil])
  let stopped = await gone.run()
  #expect(stopped == .stale)
  #expect(gone.waits.count == 2)
}

@MainActor @Test func windowReceiptDeadlineRejectsSingleFinalMatch() async {
  let probe = WindowProbe(Array(repeating: false, count: 30) + [true])
  let result = await probe.run()
  #expect(result == .timedOut)
  #expect(probe.waits.count == 30)
  #expect(probe.waits.reduce(Duration.zero, +) == .milliseconds(1500))
}

@MainActor @Test func windowReceiptCancellationStopsPolling() async {
  let probe = WindowProbe([false])
  let pending = Task { @MainActor in await probe.run() }
  pending.cancel()
  let early = await pending.value
  #expect(early == .cancelled)
  #expect(probe.requests == 0)
  var reads = 0
  let stopped = await WindowReceipt.perform(
    hidden: true,
    current: {
      reads += 1
      return false
    }, request: { true }, now: { ContinuousClock.now }, wait: { _ in throw CancellationError() })
  #expect(stopped == .cancelled)
  #expect(reads == 1)
}
