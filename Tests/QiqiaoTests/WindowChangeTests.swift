import Foundation
import Testing

@testable import Qiqiao

// Deliberately not Sendable. The desktop actor also holds non-Sendable AX objects.
private final class WindowChangeHandle {
  var requests = 0
  var reads = 0
  var value = false
}

private actor WindowChangeActor {
  let handle = WindowChangeHandle()

  func change() async -> WindowChange {
    // Keep a real suspension, but do not count unrelated executor contention
    // toward the AX deadline. Deadline handling has separate clock-driven tests.
    var instant = ContinuousClock.now
    return await WindowChange.perform(
      initial: handle.value, desired: true,
      request: {
        self.preconditionIsolated()
        handle.requests += 1
        handle.value = true
        return true
      },
      read: {
        self.preconditionIsolated()
        handle.reads += 1
        return handle.value
      }, now: { instant },
      wait: { actor, duration in
        await Task.yield()
        actor?.preconditionIsolated()
        instant += duration
      })
  }

  func checks() -> [Int] { [handle.requests, handle.reads] }
}

@Test func windowChangeChecksOnOriginalActor() async {
  let actor = WindowChangeActor()
  #expect(await actor.change() == .confirmed)
  #expect(await actor.checks() == [1, 2])
}

@Test func windowChangePollsUntilTwoConsecutiveMatchesInBothDirections() async {
  for desired in [true, false] {
    var instant = ContinuousClock.now
    let start = instant
    var states = [desired, !desired, desired, desired]
    var requests = 0
    let result = await WindowChange.perform(
      initial: !desired, desired: desired,
      request: {
        requests += 1
        return true
      },
      read: { states.removeFirst() }, now: { instant },
      wait: { _, duration in instant += duration })
    #expect(result == .confirmed && requests == 1 && states.isEmpty)
    #expect(instant - start == .milliseconds(320))
  }
}

@Test func windowChangeRejectsLostOrLateConfirmation() async {
  var instant = ContinuousClock.now
  let start = instant
  var states: [Bool?] = [true, nil]
  let stale = await WindowChange.perform(
    initial: false, desired: true, request: { true }, read: { states.removeFirst() },
    now: { instant }, wait: { _, duration in instant += duration })
  #expect(stale == .stale && states.isEmpty)
  instant = start
  let timeout = await WindowChange.perform(
    initial: false, desired: true, request: { true }, read: { instant - start >= .seconds(4) },
    now: { instant }, wait: { _, duration in instant += duration })
  #expect(timeout == .timedOut && instant - start == .seconds(4))
  instant = start
  var reads = 0
  let late = await WindowChange.perform(
    initial: false, desired: true, request: { true },
    read: {
      reads += 1
      if reads == 2 { instant += .seconds(4) }
      return true
    }, now: { instant }, wait: { _, duration in instant += duration })
  #expect(late == .timedOut && reads == 2)
  #expect(late.message(.fullScreen) != WindowChange.confirmed.message(.fullScreen))
}

@Test func windowChangeStopsBeforeDuplicateDeniedOrCancelledActions() async {
  let early = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return await WindowChange.perform(
      initial: true, desired: false,
      request: {
        Issue.record("取消后不应发送请求")
        return true
      },
      read: {
        Issue.record("取消后不应读取窗口")
        return false
      })
  }
  #expect(await early.value == .cancelled)
  var requests = 0
  var reads = 0
  for initial in [false, true] {
    let result = await WindowChange.perform(
      initial: initial, desired: true,
      request: {
        requests += 1
        return false
      },
      read: {
        reads += 1
        return true
      })
    #expect(result == (initial ? .already : .denied))
  }
  #expect(requests == 1 && reads == 0)
  let stopped = await WindowChange.perform(
    initial: false, desired: true, request: { true },
    read: {
      reads += 1
      return true
    },
    wait: { _, _ in throw CancellationError() })
  #expect(stopped == .cancelled && reads == 0)
}

@Test func closureRequiresInvalidOriginalAndReadableListWithoutHandle() {
  #expect(WindowChange.closureEvidence(role: .invalidUIElement, listed: false) == true)
  #expect(WindowChange.closureEvidence(role: .invalidUIElement, listed: true) == false)
  #expect(WindowChange.closureEvidence(role: .invalidUIElement, listed: nil) == nil)
  #expect(WindowChange.closureEvidence(role: .success, listed: false) == false)
  #expect(WindowChange.closureEvidence(role: .cannotComplete, listed: false) == nil)
  #expect(WindowChange.closureEvidence(role: .apiDisabled, listed: false) == nil)
}

@Test func fullScreenMenuRespectsLabelWhenStateChanged() {
  #expect(WindowChange.desired(.fullScreen, displayed: false, current: true))
  #expect(!WindowChange.desired(.fullScreen, displayed: true, current: false))
  #expect(!WindowChange.desired(.fullScreen, displayed: nil, current: true))
  #expect(WindowChange.desired(.minimize, displayed: true, current: true))
  #expect(!WindowChange.desired(.restore, displayed: false, current: false))
}

@MainActor @Test func applicationScopePreservesLaunchAndRequiresManualSandboxQuit() {
  let launch = Date(timeIntervalSince1970: 12345)
  let app = Target(pid: 1234, name: "示例", detail: "", appOnly: true, launched: launch)
  let rows = DesktopAccess.applications([app], windows: [])
  #expect(rows.first?.launched == launch)
  #expect(ApplicationQuit.manualOnly(sandboxed: true))
  #expect(!ApplicationQuit.manualOnly(sandboxed: false))
}

@Test func windowListRejectsRootWrongOwnerAndUnreadableHandlesBeforeListing() {
  var roles = [Int]()
  let result = WindowList.validated(
    [0, 5, 1, 2, 3, 4, 5, 6, 7], root: 0, owner: 8,
    pid: { $0 == 1 ? nil : ($0 == 2 ? 9 : 8) },
    role: {
      roles.append($0)
      if $0 == 3 { return nil }
      if $0 == 4 { return "AXApplication" }
      if $0 == 6 { return "AXButton" }
      return "AXWindow"
    })
  #expect(result == [5, 7])
  #expect(roles == [5, 3, 4, 6, 7])
}

@Test func windowListSkipsApplicationAliasesWithoutRemoteCalls() {
  let result = WindowList.validated(
    [1, 1], root: 1, owner: 8,
    pid: { _ in Issue.record("unexpected PID lookup"); return 8 },
    role: { _ in Issue.record("unexpected role read"); return "AXWindow" })
  #expect(result.isEmpty)
}

@Test func windowListPreservesDistinctSameTitleWindowsUnderRepeatedProviderEntries() {
  struct Handle: Hashable {
    let id: Int
    let title: String
  }
  let root = Handle(id: 0, title: "Probe")
  let documents = (1...1000).map { Handle(id: $0, title: "Probe") }
  let stream = documents.flatMap { [root, $0, $0] }
  var reads = 0
  let rows = WindowList.validated(
    stream, root: root, owner: 88, pid: { _ in 88 },
    role: { _ in reads += 1; return "AXWindow" })
  #expect(rows == documents)
  #expect(reads == 1000)
}

@Test func windowListCancelledScanDoesNotReadMoreHandles() async {
  let task = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return WindowList.validated(
      [1, 2, 3], root: 0, owner: 88,
      pid: { _ in Issue.record("cancelled scan read PID"); return 88 },
      role: { _ in Issue.record("cancelled scan read role"); return "AXWindow" })
  }
  #expect(await task.value.isEmpty)
}

@Test func windowAnimationRequiresFreshConfirmationAfterMissingReads() async {
  for desired in [true, false] {
    var states: [Bool?] = [desired, nil, nil, desired, desired]
    var requests = 0
    let result = await WindowChange.perform(
      initial: !desired, desired: desired, request: { requests += 1; return true },
      read: { states.removeFirst() }, retryMissing: { true }, wait: { _, _ in })
    #expect(result == .confirmed && requests == 1 && states.isEmpty)
  }
}

@Test func windowAnimationStopsOnNewInputOrPersistentLoss() async {
  for allowed in [false, true] {
    var reads = 0
    let result = await WindowChange.perform(
      initial: true, desired: false, request: { true }, read: { reads += 1; return nil },
      retryMissing: { allowed }, wait: { _, _ in })
    #expect(result == .stale && reads == (allowed ? 4 : 1))
  }
}
