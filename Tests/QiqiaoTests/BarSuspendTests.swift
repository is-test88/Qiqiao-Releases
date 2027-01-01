import AppKit
import Testing

@testable import Qiqiao

// A real compact bar without touching the system bar: the anchor is our own
// short-lived item and the saved groups name applications that never run, so
// no visibility request ever leaves the test process.
@MainActor private func collapsedCompactBar() throws -> (BarDivider, NSStatusItem, UserDefaults) {
  _ = NSApplication.shared
  let name = "qiqiao.test.suspend." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  let divider = BarDivider(defaults: defaults)
  let anchor = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  divider.anchor = anchor
  divider.anchorBound = { true }
  divider.ownerIdentifier = { "local.qiqiao.test" }
  divider.pointerHeld = { false }
  divider.visibilityRules = {
    BarRules(["arrOfNormalHidden": ["离线 >>> offline.demo"], "arrOfForEverHidden": ["保密 >>> secret.demo"]])
  }
  divider.applicationMode = true
  divider.start()
  divider.collapseIfExpanded()
  return (divider, anchor, defaults)
}

@MainActor private func release(_ bar: (BarDivider, NSStatusItem, UserDefaults)) {
  bar.0.shutdown()
  NSStatusBar.system.removeStatusItem(bar.1)
  bar.2.removePersistentDomain(forName: bar.2.volatileDomainNames.first ?? "")
}

@MainActor @Test func compactGroupsSurviveSleepDisplaySleepAndLock() throws {
  let bar = try collapsedCompactBar()
  defer { release(bar) }
  let divider = bar.0
  #expect(divider.compact && divider.mode == .collapsed && divider.hidingPrivate)
  // Sleep, display sleep and a lock screen arrive while the screen is off.
  // Wake and unlock handlers reapply the groups; nothing may expand them here.
  for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
               NSWorkspace.sessionDidResignActiveNotification] {
    divider.desktopSuspended(Notification(name: name))
    #expect(divider.mode == .collapsed)
  }
  #expect(divider.hidingPrivate && !divider.resume.pending && divider.recovery == nil)
}

@MainActor @Test func compactPauseForAMissingIconReturnsToTheGroupsByItself() throws {
  let bar = try collapsedCompactBar()
  defer { release(bar) }
  let divider = bar.0
  // The system redraws the bar and our icon is briefly not attached.
  divider.anchorBound = { false }
  divider.recheck()
  #expect(divider.mode == .expanded && divider.resume.pending)
  // The icon is attached again: the next look collapses, without a click.
  divider.anchorBound = { true }
  divider.recheck()
  #expect(divider.mode == .collapsed && !divider.resume.pending)
  #expect(divider.hidingPrivate && divider.recovery == nil)
}

@MainActor @Test func compactMissingReplyPausesWithBackoffInsteadOfStayingExpanded() throws {
  let bar = try collapsedCompactBar()
  defer { release(bar) }
  let divider = bar.0
  var clock: Duration = .seconds(50)
  divider.uptime = { clock }
  divider.activationFailed("无法保证其他图标可见，已展开。可改用下方浮条。")
  #expect(divider.mode == .expanded && divider.resume.pending && divider.recovery != nil)
  // A late reply moves the next own attempt back; app events do not retry at once.
  clock = .seconds(51)
  divider.recheck()
  #expect(divider.mode == .expanded && divider.resume.pending)
  // The icon is healthy, so the attempt that is due then must succeed.
  clock = .seconds(52.5)
  divider.recheck()
  #expect(divider.mode == .collapsed && !divider.resume.pending && divider.recovery == nil)
}

@MainActor @Test func compactRepeatedFailuresStopHidingAndRevealingIcons() throws {
  let bar = try collapsedCompactBar()
  defer { release(bar) }
  let divider = bar.0
  for attempt in 1...BarResume.maxFailures {
    divider.activationFailed("无法保证其他图标可见，已展开。可改用下方浮条。")
    #expect(divider.mode == .expanded && divider.resume.attempts == attempt)
  }
  // Giving up keeps the last reason visible instead of flapping on every event.
  #expect(divider.resume.exhausted)
  divider.recheck()
  #expect(divider.mode == .expanded && divider.recovery != nil)
}

@MainActor @Test func compactUserChoiceEndsAutomaticRecovery() throws {
  let bar = try collapsedCompactBar()
  defer { release(bar) }
  let divider = bar.0
  divider.anchorBound = { false }
  divider.recheck()
  #expect(divider.resume.pending)
  divider.anchorBound = { true }
  // The user opened Qiqiao from Finder to keep every icon on screen.
  divider.abandonResume()
  divider.recheck()
  #expect(divider.mode == .expanded && !divider.resume.pending)
}

@MainActor @Test func compactCollapseTheUserAskedForIsRetriedWhenTheIconIsMissing() throws {
  let bar = try collapsedCompactBar()
  defer { release(bar) }
  let divider = bar.0
  divider.expand(automatic: false)
  #expect(divider.mode == .expanded && !divider.resume.pending)
  divider.anchorBound = { false }
  divider.collapseIfExpanded()
  #expect(divider.mode == .expanded && divider.resume.pending)
  divider.anchorBound = { true }
  divider.recheck()
  #expect(divider.mode == .collapsed && !divider.resume.pending)
}

@MainActor @Test func compactKeepExpandedGesturesEndAutomaticRecovery() throws {
  let bar = try collapsedCompactBar()
  defer { release(bar) }
  let divider = bar.0
  divider.activationFailed("无法保证其他图标可见，已展开。可改用下方浮条。")
  #expect(divider.resume.pending && divider.mode == .expanded)
  // The status item menu says "立即展开并保持".
  divider.hold()
  #expect(!divider.resume.pending && divider.mode == .expanded)
  divider.collapseIfExpanded()
  #expect(divider.mode == .collapsed)
  divider.activationFailed("无法保证其他图标可见，已展开。可改用下方浮条。")
  #expect(divider.resume.pending)
  // The hint on the icon promises "⌥ 点击显示全部".
  divider.optionClick(flags: [])
  #expect(!divider.resume.pending && divider.mode == .expanded)
}

@MainActor @Test func compactAutomaticRecoveryWaitsUntilNoMouseButtonIsHeld() throws {
  let bar = try collapsedCompactBar()
  defer { release(bar) }
  let divider = bar.0
  var clock: Duration = .seconds(50)
  divider.uptime = { clock }
  divider.anchorBound = { false }
  divider.recheck()
  #expect(divider.resume.pending)
  divider.anchorBound = { true }
  // The user is holding an icon in a Command-drag. Hiding it now would drop it.
  divider.pointerHeld = { true }
  divider.recheck()
  #expect(divider.mode == .expanded && divider.resume.attempts == 0)
  clock = .seconds(53)
  divider.pointerHeld = { false }
  divider.recheck()
  #expect(divider.mode == .collapsed && !divider.resume.pending)
}

@MainActor @Test func compactCollapseRefusedAtOnceCountsAsOneAttempt() throws {
  let bar = try collapsedCompactBar()
  defer { release(bar) }
  let divider = bar.0
  var clock: Duration = .seconds(50)
  divider.uptime = { clock }
  divider.activationFailed("无法保证其他图标可见，已展开。可改用下方浮条。")
  #expect(divider.resume.attempts == 1)
  clock = .seconds(53)
  // From now on every request fails before it reaches the system.
  divider.ownerIdentifier = { nil }
  divider.recheck()
  #expect(divider.mode == .expanded && divider.resume.attempts == 2)
}

@MainActor @Test func compactAsyncFailuresWalkFullBackoffAndStop() throws {
  let bar = try collapsedCompactBar()
  defer { release(bar) }
  let divider = bar.0
  var clock: Duration = .seconds(10)
  divider.uptime = { clock }
  var callbacks: [(applied: @MainActor () -> Void, failed: @MainActor () -> Void)] = []
  divider.applyVisibility = { _, _, applied, failed in
    callbacks.append((applied, failed))
    return true
  }
  // Trigger initial system suspension, then simulate async XPC / audit failures.
  divider.suspend("无法保证其他图标可见，已展开。可改用下方浮条。")
  #expect(divider.mode == .expanded && divider.resume.pending && divider.resume.attempts == 0)

  let expectedDelays: [Duration] = [.seconds(2), .seconds(6), .seconds(15)]
  for (index, wait) in expectedDelays.enumerated() {
    let callsBefore = callbacks.count
    divider.recheck()
    #expect(callbacks.count == callsBefore + 1)
    #expect(divider.mode == .collapsed && divider.resume.inFlight && divider.resumeTask == nil)
    // An intermediate recheck while XPC/audit is in flight must never clear attempts.
    divider.recheck()
    #expect(divider.mode == .collapsed && divider.resume.pending && divider.resume.attempts == index)
    callbacks.last?.failed()
    #expect(divider.mode == .expanded && !divider.resume.inFlight)
    #expect(divider.resume.attempts == index + 1)
    #expect(!divider.resume.due(at: clock + wait - .milliseconds(10)))
    clock += wait
    #expect(divider.resume.due(at: clock))
  }
  // Fourth attempt fails -> exhausted, stops retrying.
  let beforeFourth = callbacks.count
  divider.recheck()
  #expect(callbacks.count == beforeFourth + 1)
  callbacks.last?.failed()
  #expect(divider.mode == .expanded && divider.resume.attempts == BarResume.maxFailures && divider.resume.exhausted)
  #expect(divider.resumeTask == nil)
  clock += .seconds(60)
  divider.recheck()
  #expect(callbacks.count == beforeFourth + 1)
}

@MainActor @Test func compactAsyncSuccessClearsResume() throws {
  let bar = try collapsedCompactBar()
  defer { release(bar) }
  let divider = bar.0
  let clock: Duration = .seconds(10)
  divider.uptime = { clock }
  var pendingApplied: (@MainActor () -> Void)?
  divider.applyVisibility = { _, _, applied, _ in
    pendingApplied = applied
    return true
  }
  divider.suspend(nil)
  divider.recheck()
  #expect(divider.mode == .collapsed && divider.resume.inFlight)
  pendingApplied?()
  #expect(divider.mode == .collapsed && divider.resume == BarResume())
}

@MainActor @Test func compactBriefRecoveriesDoNotRestartTheRetryBudget() throws {
  let bar = try collapsedCompactBar()
  defer { release(bar) }
  let divider = bar.0
  var clock: Duration = .seconds(50)
  divider.uptime = { clock }
  var requests = 0
  divider.applyVisibility = { _, _, applied, _ in
    requests += 1
    applied()
    return true
  }

  for (index, delay) in BarResume.spacing.enumerated() {
    divider.activationFailed("无法保证其他图标可见，已展开。可改用下方浮条。")
    divider.recheck()
    #expect(divider.mode == .expanded && divider.resume.attempts == index + 1)
    #expect(requests == index)
    clock += delay
    divider.recheck()
    #expect(divider.mode == .collapsed && !divider.resume.pending)
    #expect(requests == index + 1)
    clock += .seconds(1)
  }

  divider.activationFailed("无法保证其他图标可见，已展开。可改用下方浮条。")
  clock += .seconds(120)
  divider.recheck()
  #expect(divider.mode == .expanded && divider.resume.exhausted && divider.resumeTask == nil)
  #expect(requests == BarResume.spacing.count)

  divider.toggle()
  #expect(divider.mode == .collapsed && divider.resume == BarResume())
}

@MainActor @Test func compactClearingGroupsWhileResumePendingDoesNotSpin() throws {
  let bar = try collapsedCompactBar()
  defer { release(bar) }
  let divider = bar.0
  var clock: Duration = .seconds(20)
  divider.uptime = { clock }
  divider.activationFailed("无法保证其他图标可见，已展开。可改用下方浮条。")
  #expect(divider.resume.pending)
  #expect(divider.applyCompactGroups(grouped: false))
  #expect(divider.mode == .expanded && !divider.resume.pending && divider.resumeTask == nil)

  // Also when rules become empty while a resume is pending before tryResume runs.
  divider.collapseIfExpanded()
  divider.activationFailed("无法保证其他图标可见，已展开。可改用下方浮条。")
  #expect(divider.resume.pending)
  divider.visibilityRules = { BarRules() }
  clock += .seconds(3)
  divider.recheck()
  #expect(divider.mode == .expanded && !divider.resume.pending && divider.resumeTask == nil)
}

@MainActor @Test func compactDirectRefreshRefusalDoesNotScheduleZeroDelayRetry() throws {
  let bar = try collapsedCompactBar()
  defer { release(bar) }
  let divider = bar.0
  let clock: Duration = .seconds(40)
  divider.uptime = { clock }
  divider.applyVisibility = { _, _, _, _ in false }
  #expect(!divider.refreshVisibility())
  #expect(divider.mode == .expanded && divider.resume.attempts == 1)
  #expect(!divider.resume.due(at: clock))
  #expect(divider.resume.delay(from: clock) == .seconds(2))
}

@MainActor @Test func compactExpandedPrivateFailureDoesNotScheduleOrdinaryCollapse() throws {
  let bar = try collapsedCompactBar()
  defer { release(bar) }
  let divider = bar.0
  divider.expand(automatic: true)
  #expect(divider.mode == .expanded && divider.hidingPrivate && !divider.resume.pending)
  divider.activationFailed("无法保证其他图标可见，已展开。可改用下方浮条。")
  #expect(divider.mode == .expanded && !divider.resume.pending && !divider.hidingPrivate && divider.recovery != nil)

  divider.collapseIfExpanded()
  divider.expand(automatic: true)
  #expect(divider.mode == .expanded && divider.hidingPrivate)
  divider.visibilityRefused("无法安全收起这组图标，已展开。可改用下方浮条。")
  #expect(divider.mode == .expanded && !divider.resume.pending && !divider.hidingPrivate && divider.recovery != nil)
}

@MainActor @Test func compactUserExpandCancelsInFlightAutomaticRecovery() throws {
  let bar = try collapsedCompactBar()
  defer { release(bar) }
  let divider = bar.0
  divider.applyVisibility = { _, _, _, _ in true }
  divider.suspend(nil)
  divider.recheck()
  #expect(divider.mode == .collapsed && divider.resume.pending && divider.resume.inFlight)
  divider.toggle()
  #expect(divider.mode == .expanded && !divider.resume.pending && !divider.resume.inFlight)
}
