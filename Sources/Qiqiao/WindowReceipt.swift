import Foundation

@MainActor enum WindowReceipt: Equatable {
  case already, confirmed, stale, denied, cancelled, timedOut

  static func perform(hidden: Bool, current: () -> Bool?, request: () -> Bool) async
    -> WindowReceipt
  {
    await perform(
      hidden: hidden, current: current, request: request, now: { ContinuousClock.now },
      wait: { try await Task.sleep(for: $0) })
  }

  static func perform(
    hidden: Bool, current: () -> Bool?, request: () -> Bool,
    now: () -> ContinuousClock.Instant, wait: @MainActor (Duration) async throws -> Void
  ) async -> WindowReceipt {
    guard !Task.isCancelled else { return .cancelled }
    guard let initial = current() else { return .stale }
    guard initial != hidden else { return .already }
    guard !Task.isCancelled else { return .cancelled }
    let deadline = now() + .milliseconds(1500)
    guard request() else { return current() == nil ? .stale : .denied }

    // Request acceptance can precede the actual state change. A single
    // matching observation can also be transient during an app switch.
    var matched = false
    while !Task.isCancelled {
      let remaining = now().duration(to: deadline)
      guard remaining > .zero else { return .timedOut }
      do { try await wait(min(.milliseconds(50), remaining)) } catch { return .cancelled }
      guard !Task.isCancelled else { return .cancelled }
      guard now() <= deadline else { return .timedOut }
      guard let state = current() else { return .stale }
      if state == hidden && matched { return .confirmed }
      matched = state == hidden
    }
    return .cancelled
  }

  func message(hidden: Bool) -> String {
    switch self {
    case .already: hidden ? "应用已处于隐藏状态" : "应用未隐藏"
    case .confirmed: hidden ? "已隐藏应用" : "已取消隐藏应用"
    case .stale: "目标已变化，请刷新"
    case .denied: "应用未接受操作，请刷新后重试"
    case .cancelled: "已停止检查应用状态"
    case .timedOut: hidden ? "尚未确认应用已隐藏，请刷新查看" : "尚未确认应用已取消隐藏，请刷新查看"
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
