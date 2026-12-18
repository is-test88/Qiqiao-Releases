import Foundation
import Testing

@testable import Qiqiao

// Whole seconds keep the backoff arithmetic readable.
private func t(_ seconds: Double) -> Duration { .microseconds(Int(seconds * 1_000_000)) }

@Test func barResumeRetriesASystemPauseWithBackoffAndThenStops() {
  var resume = BarResume()
  #expect(!resume.pending && !resume.due(at: t(10)) && resume.delay(from: t(10)) == nil)
  resume.suspend(at: t(10))
  #expect(resume.pending && resume.due(at: t(10)))
  #expect(resume.delay(from: t(10)) == .zero)
  // The first three failures back off by 2s, 6s, and 15s; the fourth stops.
  resume.record(at: t(11), succeeded: false)
  #expect(resume.pending && !resume.due(at: t(12.99)))
  #expect(resume.delay(from: t(11)) == .seconds(2))
  #expect(resume.delay(from: t(12.5)) == .milliseconds(500))
  #expect(resume.due(at: t(13)))
  resume.record(at: t(13), succeeded: false)
  #expect(!resume.due(at: t(18.99)) && resume.due(at: t(19)))
  // While a delay runs the divider still wakes at its slow poll, never sooner.
  #expect(resume.delay(from: t(13)) == .seconds(2))
  resume.record(at: t(19), succeeded: false)
  #expect(resume.pending && !resume.exhausted)
  #expect(!resume.due(at: t(33.99)) && resume.due(at: t(34)))
  #expect(resume.delay(from: t(19)) == .seconds(2))
  resume.record(at: t(34), succeeded: false)
  // A bar that still cannot collapse must not keep hiding and revealing icons.
  #expect(resume.pending && resume.exhausted)
  #expect(!resume.due(at: t(5_000)) && resume.delay(from: t(5_000)) == nil)
}

@Test func barResumeReturnsToNormalOnceACollapseHolds() {
  var resume = BarResume()
  resume.suspend(at: t(4))
  resume.record(at: t(4), succeeded: false)
  #expect(resume.attempts == 1)
  resume.record(at: t(6), succeeded: true)
  #expect(resume == BarResume())
  #expect(!resume.due(at: t(6)) && resume.delay(from: t(6)) == nil)
  // A later system pause starts over instead of inheriting the old failures.
  resume.suspend(at: t(9))
  #expect(resume.attempts == 0 && resume.due(at: t(9)))
}

@Test func barResumeKeepsBackoffWhenTheSystemExpandsTheBarAgain() {
  var resume = BarResume()
  resume.suspend(at: t(1))
  resume.record(at: t(1), succeeded: false)
  resume.suspend(at: t(2))
  #expect(resume.attempts == 1 && !resume.due(at: t(2.99)) && resume.due(at: t(3)))
  #expect(resume.polls(at: t(2)))
}

@Test func barResumePollsSlowlyWhileTheIconIsUnavailableAndGivesUpAfterPatience() {
  var resume = BarResume()
  resume.suspend(at: t(100))
  // Due at once. An icon that is still unreachable only postpones the poll;
  // it never counts as a collapse that failed.
  #expect(resume.due(at: t(100)) && resume.delay(from: t(100)) == .zero)
  resume.postpone(at: t(100.5))
  #expect(resume.attempts == 0 && !resume.due(at: t(102.49)) && resume.due(at: t(102.5)))
  #expect(resume.delay(from: t(101)) == .seconds(1.5))
  #expect(resume.polls(at: t(219.99)))
  #expect(!resume.polls(at: t(220)) && resume.delay(from: t(220)) == nil)
  // Patience only bounds polling. An attempt that is already due is still made.
  #expect(resume.due(at: t(221)))
}

@Test func barResumeForgetsAPauseTheUserDidNotWant() {
  var resume = BarResume()
  resume.suspend(at: t(3))
  resume.record(at: t(3), succeeded: false)
  resume.clear()
  #expect(resume == BarResume())
  #expect(!resume.pending && !resume.polls(at: t(4)) && resume.delay(from: t(4)) == nil)
}

@Test func barResumePausesPollingWhileAttemptIsInFlight() {
  var resume = BarResume()
  resume.suspend(at: t(10))
  resume.beginAttempt()
  #expect(resume.inFlight && !resume.due(at: t(10)) && !resume.polls(at: t(10)) && resume.delay(from: t(10)) == nil)
  resume.postpone(at: t(10))
  #expect(resume.blockedUntil == .zero)
  resume.record(at: t(11), succeeded: false)
  #expect(!resume.inFlight && resume.attempts == 1 && resume.delay(from: t(11)) == .seconds(2))
}
