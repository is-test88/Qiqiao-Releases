import Testing

@testable import Qiqiao

@Test @MainActor func wheelTrialStartsWithTenSecondsAndKeepsWithoutRollback() {
  let trial = WheelTrial()
  var calls = 0
  #expect(trial.remaining == 0)
  trial.begin { calls += 1 }
  #expect(trial.remaining == 10)
  trial.keep()
  trial.cancel()
  #expect(trial.remaining == 0)
  #expect(calls == 0)
}

@Test @MainActor func wheelTrialTimeoutOnlyRunsLatestRollback() async throws {
  let trial = WheelTrial(duration: .milliseconds(30))
  var calls: [Int] = []
  trial.begin { calls.append(1) }
  trial.begin { calls.append(2) }
  trial.keep()
  trial.begin { calls.append(3) }
  #expect(trial.remaining == 1)
  let limit = ContinuousClock.now + .seconds(2)
  while trial.remaining > 0 && ContinuousClock.now < limit {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(trial.remaining == 0)
  #expect(calls == [3])
  trial.cancel()
  #expect(calls == [3])
}

@Test @MainActor func wheelTrialCancelIsImmediateAndAllowsRestartInRollback() async throws {
  let trial = WheelTrial(duration: .milliseconds(40))
  var calls = 0
  trial.begin { [weak trial] in
    #expect(trial?.remaining == 0)
    calls += 1
    trial?.begin { calls += 10 }
  }
  trial.cancel()
  #expect(calls == 1)
  #expect(trial.remaining == 1)
  trial.cancel()
  trial.cancel()
  #expect(trial.remaining == 0)
  #expect(calls == 11)
  try await Task.sleep(for: .milliseconds(80))
  #expect(calls == 11)
}

@Test @MainActor func wheelTrialSleepDoesNotRetainOwner() async {
  var trial: WheelTrial? = WheelTrial()
  let released = { [weak trial] in trial == nil }
  trial?.begin { Issue.record("已释放的试用不应回调") }
  await Task.yield()
  trial = nil
  #expect(released())
}

@Test @MainActor func wheelTrialRoundsUpUntilTheDeadline() {
  // Sample the same rounding function synchronously. Under concurrent builds
  // the main actor may legitimately resume after the entire trial has ended.
  for (duration, expected) in [
    (Duration.zero, 0), (.nanoseconds(1), 1), (.milliseconds(999), 1),
    (.seconds(1), 1), (.seconds(1) + .nanoseconds(1), 2), (.milliseconds(1030), 2)
  ] {
    let trial = WheelTrial(duration: duration)
    var calls = 0
    trial.begin { calls += 1 }
    #expect(trial.remaining == expected)
    trial.keep()
    #expect(calls == (expected == 0 ? 1 : 0))
  }
}

// Verify an actual decrement and keep under a full user-facing trial window.
@Test @MainActor func wheelTrialCountdownCanBeKept() async throws {
  let trial = WheelTrial()
  var calls = 0
  trial.begin { calls += 1 }
  #expect(trial.remaining == 10)
  let limit = ContinuousClock.now + .seconds(5)
  while trial.remaining == 10 && ContinuousClock.now < limit {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect((1...9).contains(trial.remaining))
  trial.keep()
  #expect(trial.remaining == 0 && calls == 0)
}
