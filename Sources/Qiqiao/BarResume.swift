import Foundation

/// Compact mode hides groups through the system. Sleep, a lock screen, display
/// changes and a slow system reply are not user choices, so the expanded bar
/// they cause is only a pause: Qiqiao returns to the collapsed groups itself.
/// Times are `systemUptime` values so a clock change cannot shorten a wait.
struct BarResume: Equatable, Sendable {
  // A bar that still cannot collapse must not keep hiding and revealing icons.
  static let spacing: [Duration] = [.seconds(2), .seconds(6), .seconds(15)]
  static let maxFailures = spacing.count + 1
  static let poll: Duration = .seconds(2)
  static let patience: Duration = .seconds(120)
  private(set) var pending = false
  private(set) var inFlight = false
  private(set) var attempts = 0
  private(set) var blockedUntil: Duration = .zero
  private(set) var giveUpAt: Duration = .zero
  private var stableAt: Duration = .zero

  var exhausted: Bool { attempts >= Self.maxFailures }

  /// The system replaced a collapsed bar with an expanded one.
  mutating func suspend(at now: Duration) {
    if !pending {
      if now >= stableAt { attempts = 0 }
      blockedUntil = .zero
      giveUpAt = now + Self.patience
    }
    pending = true
    inFlight = false
  }

  /// Marks an asynchronous collapse attempt as in progress so intermediate
  /// rechecks do not mistake the collapsed state for completion.
  mutating func beginAttempt() {
    guard pending else { return }
    inFlight = true
  }

  /// The bar is collapsed again, or the user chose to keep it expanded.
  mutating func clear() { self = Self() }

  /// An own collapse may be tried now.
  func due(at now: Duration) -> Bool {
    pending && !inFlight && !exhausted && now >= blockedUntil
  }

  /// Nothing was tried because the icon is not ready. Look again later.
  mutating func postpone(at now: Duration) {
    guard pending, !inFlight else { return }
    blockedUntil = max(blockedUntil, now + Self.poll)
  }

  /// Time to wait before the next look, or nil when nothing is pending.
  func delay(from now: Duration) -> Duration? {
    guard polls(at: now) else { return nil }
    return max(.zero, min(blockedUntil, now + Self.poll) - now)
  }

  func polls(at now: Duration) -> Bool {
    pending && !inFlight && !exhausted && now < giveUpAt
  }

  /// Outcome of a collapse tried at `now`. A failure moves the next try back.
  mutating func record(at now: Duration, succeeded: Bool) {
    guard pending else { return }
    inFlight = false
    if succeeded {
      if attempts == 0 || exhausted {
        clear()
      } else {
        // One accepted request does not prove that visibility will hold.
        pending = false
        stableAt = now + Self.patience
      }
      return
    }
    if !exhausted { attempts += 1 }
    if !exhausted {
      blockedUntil = now + Self.spacing[attempts - 1]
    }
  }
}
