import Foundation
import Synchronization
import Testing
@testable import Qiqiao

@MainActor @Test func windowFocusNeedsTwoConsecutiveExactMatches() async {
  var clock = ContinuousClock.now
  var samples = [true, false, true, true]
  let result = await WindowFocusReceipt.verify(
    current: { true }, frontmost: { true }, focused: { samples.removeFirst() },
    now: { clock }, wait: { clock += $0 })
  #expect(result == .confirmed)
  #expect(samples.isEmpty)
}

@MainActor @Test func windowFocusAppOnlyAndLateReadCannotConfirm() async {
  for late in [false, true] {
    var clock = ContinuousClock.now
    var reads = 0
    let result = await WindowFocusReceipt.verify(
      current: { true }, frontmost: { true },
      focused: {
        reads += 1
        if late && reads == 2 { clock += .seconds(1) }
        return late
      }, now: { clock }, wait: { clock += $0 })
    #expect(result == .unconfirmed)
    #expect(reads == (late ? 2 : 12))
  }
}

@MainActor @Test func windowFocusAbandonsStaleFeedbackDuringRead() async {
  for switched in [true, false] {
    var clock = ContinuousClock.now
    var reads = 0
    let result = await WindowFocusReceipt.verify(
      current: { switched || reads < 2 }, frontmost: { !switched || reads < 2 },
      focused: { reads += 1; return true },
      now: { clock }, wait: { clock += $0 })
    #expect(result == .superseded)
    #expect(reads == 2)
  }
}

@MainActor @Test func windowFocusWaitsForActivationAndStopsOnCancellation() async {
  var clock = ContinuousClock.now
  var ticks = 0
  var reads = 0
  let result = await WindowFocusReceipt.verify(
    current: { true }, frontmost: { ticks > 2 }, focused: { reads += 1; return true },
    now: { clock }, wait: { ticks += 1; clock += $0 })
  #expect(result == .confirmed)
  #expect(reads == 2 && ticks == 4)
  let cancelled = await WindowFocusReceipt.verify(
    current: { true }, frontmost: { true }, focused: { reads += 1; return true },
    wait: { _ in throw CancellationError() })
  #expect(cancelled == .superseded && reads == 2)
}

@MainActor @Test func windowFocusMissingActivationIsNotCancellation() async {
  var clock = ContinuousClock.now
  let start = clock
  var reads = 0
  let result = await WindowFocusReceipt.verify(
    current: { true }, frontmost: { false }, focused: { reads += 1; return true },
    now: { clock }, wait: { clock += $0 })
  #expect(result == .activationTimedOut)
  #expect(clock - start == .milliseconds(480))
  #expect(reads == 0)
}

@MainActor @Test func windowFocusOneMatchAtDeadlineIsNotEnough() async {
  var clock = ContinuousClock.now
  let start = clock
  let result = await WindowFocusReceipt.verify(
    current: { true }, frontmost: { true }, focused: { clock - start == .milliseconds(480) },
    now: { clock }, wait: { clock += $0 })
  #expect(result == .unconfirmed)
}

@MainActor @Test func windowFocusNewSelectionBeforeArrivalIsSilent() async {
  var clock = ContinuousClock.now
  var current = true
  let result = await WindowFocusReceipt.verify(
    current: { current }, frontmost: { false }, focused: { Issue.record("Unexpected focus read"); return false },
    now: { clock }, wait: { current = false; clock += $0 })
  #expect(result == .superseded)
}

@MainActor @Test func windowFocusTimeoutRespectsThirdApp() {
  #expect(WindowFocusReceipt.canPresentTimeout(initial: 17, target: 21, front: 17))
  // The target arrived between the last sample and presenting the timeout.
  #expect(!WindowFocusReceipt.canPresentTimeout(initial: 17, target: 21, front: 21))
  #expect(!WindowFocusReceipt.canPresentTimeout(initial: 21, target: 21, front: 21))
  #expect(WindowFocusReceipt.canPresentTimeout(initial: 17, target: 21, front: nil))
  #expect(!WindowFocusReceipt.canPresentTimeout(initial: 17, target: 21, front: 29))
  #expect(!WindowFocusReceipt.canPresentTimeout(initial: nil, target: 21, front: 29))
}

@MainActor @Test func windowFocusLeavesBetweenConsecutiveReads() async {
  var clock = ContinuousClock.now
  var reads = 0
  var ticks = 0
  let result = await WindowFocusReceipt.verify(
    current: { true }, frontmost: { ticks == 1 },
    focused: { reads += 1; return true },
    now: { clock }, wait: { ticks += 1; clock += $0 })
  #expect(result == .superseded && reads == 1 && ticks == 2)
}

@MainActor @Test func windowFocusSupersededRestoreCannotRaiseOldWindow() async {
  let selection = CyclePointer.revision
  let (started, signal) = AsyncStream<Void>.makeStream()
  var raised = false
  let operation = Task { @MainActor in
    defer { signal.finish() }
    let result = await WindowChange.perform(
      initial: true, desired: false, request: { signal.yield(()); return true },
      read: { false })
    if result == .confirmed && !Task.isCancelled { raised = true }
  }
  CyclePointer.track(operation, selection: selection)
  for await _ in started { break }
  CyclePointer.cancel()
  await operation.value
  #expect(operation.isCancelled)
  #expect(!raised)
}

@Test func windowInputDuringRestoreOrTabConfirmationStopsContinuation() async {
  let counts = Mutex(Array(repeating: UInt32(0), count: 5))
  for position in 0..<5 {
    let input = WindowInput { counts.withLock { $0 } }
    #expect(input.permitsContinuation(after: .already))
    #expect(input.permitsContinuation(after: .confirmed))
    for failed in [WindowChange.denied, .unavailable, .stale, .timedOut, .cancelled] {
      #expect(!input.permitsContinuation(after: failed))
    }
    let result = await WindowChange.perform(
      initial: false, desired: true, request: { true }, read: { true },
      wait: { _, _ in counts.withLock { $0[position] &+= 1 } })
    #expect(result == .confirmed)
    #expect(!input.permitsContinuation(after: result))
    #expect(!input.permitsContinuation(after: .already))
  }
}

@Test func windowInputCancelledWithoutNewEventsCannotRaise() async {
  let permitted = await Task {
    let input = WindowInput { [0] }
    withUnsafeCurrentTask { $0?.cancel() }
    return input.permitsContinuation(after: .confirmed)
  }.value
  #expect(!permitted)
}

@MainActor @Test func windowActivationChecksActualForeground() async {
  for accepted in [true, false] {
    var front: pid_t = 10
    var retries = 0
    let result = await WindowActivation.resolve(
      initial: 10, target: 20, current: { true }, front: { front },
      request: { accepted }, fallback: { retries += 1; front = 20; return true }, wait: { _ in })
    #expect(result && retries == 1)
  }
}

@MainActor @Test func windowActivationNeverOverridesANewerSelection() async {
  for changedApp in [true, false] {
    var valid = true
    var front: pid_t = 10
    var retries = 0
    let result = await WindowActivation.resolve(
      initial: 10, target: 20, current: { valid }, front: { front },
      request: { true }, fallback: { retries += 1; return true },
      wait: { _ in if changedApp { front = 30 } else { valid = false } })
    #expect(!result && retries == 0)
  }
}

@MainActor @Test func windowActivationDoesNotAssumeSuccess() async {
  var retries = 0
  let result = await WindowActivation.resolve(
    initial: 10, target: 20, current: { true }, front: { 10 },
    request: { true }, fallback: { retries += 1; return true }, wait: { _ in })
  #expect(!result && retries == 1)
}

@MainActor @Test func windowActivationReopenPolicyAndForcedFrontmostReopen() async {
  #expect(WindowActivation.shouldReopen(appOnly: true, hidden: false, visibleWindows: false, regularPolicy: true))
  #expect(!WindowActivation.shouldReopen(appOnly: false, hidden: false, visibleWindows: false, regularPolicy: true))
  #expect(!WindowActivation.shouldReopen(appOnly: true, hidden: true, visibleWindows: false, regularPolicy: true))
  #expect(!WindowActivation.shouldReopen(appOnly: true, hidden: false, visibleWindows: true, regularPolicy: true))
  #expect(!WindowActivation.shouldReopen(appOnly: true, hidden: false, visibleWindows: false, regularPolicy: false))

  var normalRequests = 0
  let normalResult = await WindowActivation.resolve(
    initial: 20, target: 20, current: { true }, front: { 20 },
    request: { normalRequests += 1; return true }, fallback: { false }, wait: { _ in })
  #expect(normalResult && normalRequests == 0)

  var forcedRequests = 0
  let forcedResult = await WindowActivation.resolve(
    initial: 20, target: 20, current: { true }, front: { 20 },
    forceRequest: true,
    request: { forcedRequests += 1; return true }, fallback: { false }, wait: { _ in })
  #expect(forcedResult && forcedRequests == 1)
}
