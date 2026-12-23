import Foundation
import Testing

@testable import Qiqiao

@MainActor @Test func shotCountdownOnlyRunsForEnabledDelays() async throws {
  for seconds in [0, -1, 1, 2, 4, 6, 30, Int.max] {
    try await ShotCountdown.run(
      seconds: seconds, show: { _, _ in Issue.record("意外显示浮窗") },
      hide: { Issue.record("意外清理浮窗") }, sleep: { _ in Issue.record("意外等待") })
  }
}

@MainActor @Test func shotCountdownClearsBeforeCaptureGracePeriod() async throws {
  for seconds in [3, 5, 10] {
    var values: [Int] = []
    var delays: [Duration] = []
    var hidden = 0
    try await ShotCountdown.run(
      seconds: seconds,
      show: { value, _ in
        values.append(value)
      },
      hide: {
        hidden += 1
        #expect(delays.count == seconds)
      },
      sleep: { duration in
        if duration == .milliseconds(100) { #expect(hidden == 1) }
        delays.append(duration)
      })
    #expect(values == Array((1...seconds).reversed()))
    #expect(delays == Array(repeating: Duration.seconds(1), count: seconds) + [.milliseconds(100)])
    #expect(hidden == 1)
  }
}

@MainActor @Test func shotCountdownClickCancelsDuringFinalTick() async {
  var values: [Int] = []
  var hidden = 0
  var click: (@MainActor () -> Void)?
  do {
    try await ShotCountdown.run(
      seconds: 3,
      show: { value, choose in
        values.append(value)
        click = { choose(.cancel) }
      },
      hide: {
        hidden += 1
        click = nil
      },
      sleep: { duration in
        #expect(duration == .seconds(1))
        if values.last == 1 { click?() }
        try Task.checkCancellation()
      })
    Issue.record("已取消的截图不能继续")
  } catch { #expect(error is CancellationError) }
  #expect(values == [3, 2, 1])
  #expect(hidden == 1)
}

@MainActor @Test func shotCountdownOuterCancellationInterruptsPendingTick() async {
  var hidden = 0
  let task = Task { @MainActor in
    try await ShotCountdown.run(
      seconds: 10,
      show: { _, _ in
        withUnsafeCurrentTask { $0?.cancel() }
      }, hide: { hidden += 1 },
      sleep: { _ in
        try Task.checkCancellation()
        Issue.record("已取消的任务不应继续倒计时")
      })
  }
  do {
    try await task.value
    Issue.record("外层取消被忽略")
  } catch { #expect(error is CancellationError) }
  #expect(hidden == 1)
}

@MainActor @Test func shotCountdownCleansUpWhenTimerFails() async {
  struct TimerError: Error {}
  var hidden = 0
  do {
    try await ShotCountdown.run(
      seconds: 5, show: { _, _ in }, hide: { hidden += 1 },
      sleep: { _ in throw TimerError() })
    Issue.record("计时异常被忽略")
  } catch { #expect(error is TimerError) }
  #expect(hidden == 1)
}

@MainActor @Test func earlyShutterStillClearsThePanelAndHonorsOuterCancellation() async throws {
  var ticks: [Int] = []
  var hidden = false
  var cleared = false
  try await ShotCountdown.run(
    seconds: 10,
    show: { remaining, choose in
      ticks.append(remaining)
      if remaining == 8 {
        choose(.capture)
        choose(.cancel)
      }
    }, hide: { hidden = true },
    sleep: { duration in
      if duration == .milliseconds(100) {
        #expect(hidden)
        cleared = true
      }
      try Task.checkCancellation()
    })
  #expect(ticks == [10, 9, 8])
  #expect(cleared)

  var hides = 0
  let task = Task { @MainActor in
    try await ShotCountdown.run(
      seconds: 3, show: { _, choose in
        choose(.capture)
        withUnsafeCurrentTask { $0?.cancel() }
      }, hide: { hides += 1 }, sleep: { _ in try Task.checkCancellation() })
  }
  await #expect(throws: CancellationError.self) { try await task.value }
  #expect(hides == 1)
}

@MainActor @Test func cancelIsFinalEvenIfTheShutterIsClickedAgain() async {
  await #expect(throws: CancellationError.self) {
    try await ShotCountdown.run(
      seconds: 5, show: { _, choose in
        choose(.cancel)
        choose(.capture)
      }, hide: {}, sleep: { _ in try Task.checkCancellation() })
  }
}
