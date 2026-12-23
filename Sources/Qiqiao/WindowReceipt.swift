import AppKit
import Foundation

@MainActor enum WindowReceipt: Equatable {
  case already, confirmed, stale, denied, cancelled, timedOut

  static func perform(hidden: Bool, current: () -> Bool?, request: () -> Bool,
                      fallback: () -> Bool = { false }) async
    -> WindowReceipt
  {
    await perform(
      hidden: hidden, current: current, request: request, fallback: fallback, now: { ContinuousClock.now },
      wait: { try await Task.sleep(for: $0) })
  }

  static func perform(
    hidden: Bool, current: () -> Bool?, request: () -> Bool, fallback: () -> Bool = { false },
    now: () -> ContinuousClock.Instant, wait: @MainActor (Duration) async throws -> Void
  ) async -> WindowReceipt {
    guard !Task.isCancelled else { return .cancelled }
    guard let initial = current() else { return .stale }
    guard initial != hidden else { return .already }
    guard !Task.isCancelled else { return .cancelled }
    let start = now()
    let deadline = start + .milliseconds(1500)
    // AppKit can return false while a regular window is already changing
    // visibility. Verify both return values. Never send a second request
    // after observing the desired state, even if it was only transient.
    var accepted = request()
    var canRetry = !accepted
    var observed = false
    var matched = false
    while !Task.isCancelled {
      let remaining = now().duration(to: deadline)
      guard remaining > .zero else { return .timedOut }
      do { try await wait(min(.milliseconds(50), remaining)) } catch { return .cancelled }
      guard !Task.isCancelled else { return .cancelled }
      guard now() <= deadline else { return .timedOut }
      guard let state = current() else { return .stale }
      if state == hidden {
        if matched { return .confirmed }
        matched = true
        observed = true
      } else {
        matched = false
        if !observed && canRetry && now() >= start + .milliseconds(250) {
          canRetry = false
          accepted = fallback()
        }
        if !observed && !accepted && now() >= start + .milliseconds(500) { return .denied }
      }
    }
    return .cancelled
  }

  func message(hidden: Bool) -> String {
    switch self {
    case .already: hidden ? "应用已处于隐藏状态" : "应用未隐藏"
    case .confirmed: hidden ? "已隐藏应用" : "已取消隐藏应用"
    case .stale: "目标已变化，请刷新"
    case .denied: hidden ? "应用仍在显示，请刷新后重试" : "应用仍处于隐藏状态，请刷新后重试"
    case .cancelled: "请刷新列表查看结果"
    case .timedOut: hidden ? "请刷新列表，查看应用是否已隐藏" : "请刷新列表，查看应用是否已显示"
    }
  }
}

// A successful AXRaise only acknowledges the request. Sample the exact focused
// handle twice, bracketing each asynchronous read with frontmost-app checks.
@MainActor enum WindowFocusReceipt: Equatable {
  case confirmed, unconfirmed, activationTimedOut, superseded

  // Neither a third app nor a target arriving just after the deadline should lose focus.
  static func canPresentTimeout(initial: pid_t?, target: pid_t, front: pid_t?) -> Bool {
    front != target && (front == initial || front == nil)
  }

  static func verify(
    current: () -> Bool, frontmost: () -> Bool, focused: @MainActor () async -> Bool,
    now: () -> ContinuousClock.Instant = { .now },
    wait: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) async -> Self {
    let deadline = now() + .milliseconds(480)
    var arrived = false
    var matched = false
    while !Task.isCancelled && current() {
      let remaining = now().duration(to: deadline)
      guard remaining > .zero else { break }
      do { try await wait(min(.milliseconds(40), remaining)) } catch { return .superseded }
      guard !Task.isCancelled, current() else { return .superseded }
      guard now() <= deadline else { break }
      guard frontmost() else {
        if arrived { return .superseded }
        continue
      }
      arrived = true
      let hit = await focused()
      guard !Task.isCancelled, current(), frontmost() else { return .superseded }
      guard now() <= deadline else { break }
      if hit && matched { return .confirmed }
      matched = hit
    }
    guard !Task.isCancelled, current() else { return .superseded }
    if !arrived { return .activationTimedOut }
    return frontmost() ? .unconfirmed : .superseded
  }
}

// macOS may accept an activation request but leave the previous app in front.
// Retry once only while the original selection and foreground are still valid.
@MainActor enum WindowActivation {
  static func shouldReopen(appOnly: Bool, hidden: Bool, visibleWindows: Bool, regularPolicy: Bool)
    -> Bool
  {
    appOnly && !hidden && !visibleWindows && regularPolicy
  }

  // Reopen windowless / closed-to-tray / off-Space apps the same way clicking
  // their Dock icon does, while unhiding hidden apps without spawning extra windows.
  @discardableResult
  static func activateApplication(
    _ app: NSRunningApplication, appOnly: Bool, hasVisibleWindows: Bool? = nil
  ) -> Bool {
    guard !app.isTerminated else { return false }
    let wasHidden = app.isHidden
    if wasHidden { _ = app.unhide() }
    let visible = hasVisibleWindows ?? !WindowSurface.visible(owners: [app.processIdentifier]).isEmpty
    if shouldReopen(
      appOnly: appOnly, hidden: wasHidden, visibleWindows: visible,
      regularPolicy: app.activationPolicy == .regular),
      let url = app.bundleURL
    {
      let config = NSWorkspace.OpenConfiguration()
      config.activates = true
      config.createsNewApplicationInstance = false
      config.hides = false
      config.hidesOthers = false
      NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
        guard error != nil else { return }
        DispatchQueue.main.async {
          if !app.isTerminated { _ = app.activate(options: .activateAllWindows) }
        }
      }
      return true
    }
    return appOnly ? app.activate(options: .activateAllWindows) : app.activate()
  }

  static func resolve(
    initial: pid_t?, target: pid_t, current: () -> Bool, front: () -> pid_t?,
    forceRequest: Bool = false,
    request: () -> Bool, fallback: () -> Bool,
    wait: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) async -> Bool {
    guard current() else { return false }
    if front() == target {
      if forceRequest { _ = request() }
      return true
    }
    guard front() == initial else { return false }
    let accepted = request()
    for tick in 0...15 {
      guard current() else { return false }
      let active = front()
      if active == target { return true }
      guard active == initial || active == nil else { return false }
      if tick == (accepted ? 3 : 0), active == initial, initial != nil {
        _ = fallback()
      }
      if tick == 15 { break }
      do { try await wait(.milliseconds(25)) } catch { return false }
    }
    return false
  }
}
