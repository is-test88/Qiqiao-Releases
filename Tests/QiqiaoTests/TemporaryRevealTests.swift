import AppKit
import Foundation
import Testing

@testable import Qiqiao

@Test func temporaryRevealRequiresEnabledOuterAndCollapsedInner() {
  let modes: [DividerMode] = [.off, .expanded, .collapsed]
  for outer in modes {
    for inner in modes {
      var reveal = TemporaryReveal()
      #expect(!reveal.active)
      #expect(reveal.decision(UUID(), busy: true, valid: false) == .stale)
      let ticket = reveal.begin(outer: outer, inner: inner)
      let allowed = outer != .off && inner == .collapsed
      #expect((ticket != nil) == allowed)
      #expect(reveal.active == allowed)
      if let ticket {
        #expect(
          reveal.decision(ticket, busy: false, valid: true)
            == .restore(collapseOuter: outer == .collapsed))
      }
    }
  }
}

@Test func temporaryRevealRenewalsRetainOriginalOuterMode() throws {
  for original in [DividerMode.collapsed, .expanded] {
    var reveal = TemporaryReveal()
    let first = reveal.begin(outer: original, inner: .collapsed)
    var tickets = [try #require(first)]
    for outer in [DividerMode.expanded, .collapsed, .expanded] {
      let next = reveal.begin(outer: outer, inner: .expanded)
      let current = try #require(next)
      #expect(reveal.active)
      #expect(!tickets.contains(current))
      for old in tickets {
        #expect(reveal.decision(old, busy: false, valid: true) == .stale)
        #expect(reveal.decision(old, busy: true, valid: false) == .stale)
      }
      #expect(
        reveal.decision(current, busy: false, valid: true)
          == .restore(collapseOuter: original == .collapsed))
      tickets.append(current)
    }
  }
}

@Test func temporaryRevealCannotRenewWithDisabledDivider() throws {
  for (outer, inner) in [(DividerMode.off, DividerMode.expanded), (.expanded, .off), (.off, .off)] {
    var reveal = TemporaryReveal()
    let first = reveal.begin(outer: .collapsed, inner: .collapsed)
    try #require(first != nil)
    let denied = reveal.begin(outer: outer, inner: inner)
    #expect(denied == nil)
  }
}

@Test func temporaryRevealWaitsUntilIdleBeforeCheckingLayout() throws {
  var reveal = TemporaryReveal()
  let first = reveal.begin(outer: .collapsed, inner: .collapsed)
  let ticket = try #require(first)
  #expect(reveal.decision(ticket, busy: true, valid: true) == .wait)
  #expect(reveal.decision(ticket, busy: true, valid: false) == .wait)
  #expect(reveal.active)
  #expect(reveal.decision(ticket, busy: false, valid: false) == .release)
}

@Test func temporaryRevealCancellationForgetsTicketsAndOriginalMode() throws {
  var reveal = TemporaryReveal()
  let first = reveal.begin(outer: .collapsed, inner: .collapsed)
  let ticket = try #require(first)
  #expect(reveal.decision(ticket, busy: true, valid: true) == .wait)
  reveal.cancel()
  reveal.cancel()
  #expect(!reveal.active)
  #expect(reveal.decision(ticket, busy: false, valid: true) == .stale)
  let invalid = reveal.begin(outer: .expanded, inner: .expanded)
  #expect(invalid == nil)
  let next = reveal.begin(outer: .expanded, inner: .collapsed)
  let current = try #require(next)
  #expect(reveal.decision(ticket, busy: true, valid: false) == .stale)
  #expect(reveal.decision(current, busy: false, valid: true) == .restore(collapseOuter: false))
}

@Test func temporaryRevealRequiresExplicitOptInAndPlainOption() {
  for extra: NSEvent.ModifierFlags in [.command, .control, .shift, .function, .help] {
    #expect(!TemporaryReveal.enabled(true, flags: [.option, extra]))
  }
  #expect(!TemporaryReveal.enabled(false, flags: .option))
  #expect(!TemporaryReveal.enabled(true, flags: []))
  #expect(TemporaryReveal.enabled(true, flags: .option))
  #expect(TemporaryReveal.enabled(true, flags: [.option, .capsLock]))
}

@Test func temporaryRevealPreservesPendingCollapseAndAutomaticPolicy() {
  var reveal = TemporaryReveal()
  _ = reveal.begin(outer: .expanded, inner: .collapsed, pendingCollapse: true, automatic: true)
  #expect(reveal.originalCollapsed == true)
  #expect(!reveal.resumeAutomatic)
  reveal.cancel()
  _ = reveal.begin(outer: .expanded, inner: .collapsed, automatic: true)
  _ = reveal.begin(outer: .expanded, inner: .expanded)
  #expect(reveal.originalCollapsed == false)
  #expect(reveal.resumeAutomatic)
  reveal.cancel()
  #expect(!reveal.resumeAutomatic)
}

@Test func temporaryRevealReturnsOnlyOnceAndNeverBeforeExpiry() throws {
  var reveal = TemporaryReveal()
  let started = reveal.begin(outer: .collapsed, inner: .collapsed)
  let ticket = try #require(started)
  let early = reveal.takeVisibleRequest()
  #expect(early == nil)
  let parked = reveal.expire(ticket, hidden: true, busy: true, valid: false)
  #expect(parked == .awaitRow)
  #expect(reveal.active && reveal.waitingForRow == ticket)
  let resumed = reveal.takeVisibleRequest()
  let duplicate = reveal.takeVisibleRequest()
  #expect(resumed == ticket && duplicate == nil)
  #expect(reveal.decision(ticket, busy: true, valid: true) == .wait)
  #expect(reveal.decision(ticket, busy: false, valid: true) == .restore(collapseOuter: true))
}

@Test func temporaryRevealParkedRequestCannotOutliveRenewalOrCancel() throws {
  var reveal = TemporaryReveal()
  let started = reveal.begin(outer: .expanded, inner: .collapsed, automatic: true)
  let first = try #require(started)
  _ = reveal.expire(first, hidden: true, busy: false, valid: false)
  let renewed = reveal.begin(outer: .expanded, inner: .expanded)
  let second = try #require(renewed)
  _ = reveal.expire(first, hidden: true, busy: false, valid: false)
  #expect(reveal.waitingForRow == nil && reveal.resumeAutomatic)
  _ = reveal.expire(second, hidden: true, busy: false, valid: false)
  #expect(reveal.waitingForRow == second)
  reveal.cancel()
  _ = reveal.expire(second, hidden: true, busy: false, valid: false)
  let late = reveal.takeVisibleRequest()
  #expect(late == nil && !reveal.active)
}
