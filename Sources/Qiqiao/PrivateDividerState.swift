import AppKit
import Observation

@MainActor @Observable final class PrivateDividerState {
  private(set) var mode = DividerMode.off

  func installed() {
    if mode == .off { mode = .expanded }
  }

  func hide(layout: PrivateDividerLayout?) -> Bool {
    guard mode == .expanded, layout?.valid(hidden: false) == true else { return false }
    mode = .collapsed
    return true
  }

  func reveal() {
    if mode == .collapsed { mode = .expanded }
  }

  func remove() { mode = .off }

  // A collapsed outer divider moves the lock outside the visible strip.
  // Keep the inner width intact until the outer control is reachable again.
  func verify(outer: DividerMode, connected: Bool, layout: PrivateDividerLayout?) -> Bool {
    guard mode != .off else { return true }
    guard connected, outer != .off else {
      remove()
      return false
    }
    if outer == .expanded && mode == .collapsed && layout?.valid(hidden: true) != true {
      reveal()
      return false
    }
    return true
  }
}

// Only a deliberate request may reveal the inner zone. Renewing a request
// keeps the original outer position and invalidates the previous timer.
struct TemporaryReveal {
  enum Decision: Equatable {
    case stale, wait, awaitRow, release, restore(collapseOuter: Bool)
  }

  private var ticket: UUID?
  private(set) var waitingForRow: UUID?
  private var collapsed = false
  private(set) var resumeAutomatic = false
  var originalCollapsed: Bool? { active ? collapsed : nil }
  var active: Bool { ticket != nil }

  mutating func begin(outer: DividerMode, inner: DividerMode,
    pendingCollapse: Bool = false, automatic: Bool = false
  ) -> UUID? {
    guard outer != .off, inner != .off, active || inner == .collapsed else { return nil }
    if !active {
      collapsed = pendingCollapse || outer == .collapsed
      resumeAutomatic = !collapsed && automatic
    }
    let next = UUID()
    waitingForRow = nil
    ticket = next
    return next
  }

  // Park only an expired request. Early geometry notifications must never
  // shorten a renewed ten-second interval.
  mutating func expire(_ id: UUID, hidden: Bool, busy: Bool, valid: Bool) -> Decision {
    guard ticket == id else { return .stale }
    if hidden {
      waitingForRow = id
      return .awaitRow
    }
    return decision(id, busy: busy, valid: valid)
  }

  mutating func takeVisibleRequest() -> UUID? {
    defer { waitingForRow = nil }
    return waitingForRow
  }

  func decision(_ id: UUID, busy: Bool, valid: Bool) -> Decision {
    guard ticket == id else { return .stale }
    if busy { return .wait }
    return valid ? .restore(collapseOuter: collapsed) : .release
  }

  static func enabled(_ optedIn: Bool, flags: NSEvent.ModifierFlags) -> Bool {
    optedIn && flags.intersection([.option, .command, .shift, .control, .function, .help]) == .option
  }

  @MainActor static func timer(
    after delay: Duration = .seconds(10), _ attempt: @escaping @MainActor () -> Bool
  ) -> Task<Void, Never> {
    Task {
      do {
        if delay > .zero { try await Task.sleep(for: delay) }
        while !Task.isCancelled && !attempt() {
          try await Task.sleep(for: .milliseconds(500))
        }
      } catch { return }
    }
  }

  mutating func cancel() {
    waitingForRow = nil
    ticket = nil
    resumeAutomatic = false
  }
}
