import Foundation
import Testing

@testable import Qiqiao

@MainActor private final class WindowProbe {
  var states: [Bool?]
  var accepts = true
  var requests = 0
  var acceptsFallback = false
  var fallbacks = 0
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
      }, fallback: {
        self.fallbacks += 1
        return self.acceptsFallback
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
  #expect(denied.requests == 1 && denied.fallbacks == 1 && denied.waits.count == 10)
  let gone = WindowProbe([false, true, nil])
  let stopped = await gone.run()
  #expect(stopped == .stale)
  #expect(gone.waits.count == 2)
}

@MainActor @Test func windowReceiptChecksVisibilityEvenWhenAppKitReturnsFalse() async {
  for hidden in [true, false] {
    let changed = WindowProbe([!hidden, !hidden, hidden, hidden])
    changed.accepts = false
    #expect(await changed.run(hidden: hidden) == .confirmed)
    #expect(changed.requests == 1 && changed.fallbacks == 0)
    let transient = WindowProbe([!hidden, hidden, !hidden])
    transient.accepts = false
    #expect(await transient.run(hidden: hidden) == .timedOut)
    #expect(transient.fallbacks == 0)
    let gone = WindowProbe([!hidden, !hidden, nil])
    gone.accepts = false
    #expect(await gone.run(hidden: hidden) == .stale)
    #expect(gone.fallbacks == 0)
    let delayed = WindowProbe(Array(repeating: !hidden, count: 12) + [hidden, hidden])
    delayed.accepts = false
    delayed.acceptsFallback = true
    #expect(await delayed.run(hidden: hidden) == .confirmed)
    #expect(delayed.requests == 1 && delayed.fallbacks == 1)
  }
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
