import Observation

@MainActor @Observable final class WheelTrial {
  private(set) var remaining = 0
  private let duration: Duration
  @ObservationIgnored private var timer: Task<Void, Never>?
  @ObservationIgnored private var rollback: (@MainActor () -> Void)?

  init(duration: Duration = .seconds(10)) {
    self.duration = duration
  }

  deinit { timer?.cancel() }

  func begin(onTimeout: @escaping @MainActor () -> Void) {
    keep()
    guard duration > .zero else {
      onTimeout()
      return
    }
    rollback = onTimeout
    let deadline = ContinuousClock.now + duration
    remaining = Self.secondsLeft(duration)
    timer = Task { [weak self] in
      // Recompute from a single deadline even if the run loop stalls or the Mac sleeps.
      while !Task.isCancelled, self != nil {
        let left = ContinuousClock.now.duration(to: deadline)
        guard left > .zero else {
          self?.timer = nil
          self?.cancel()
          return
        }
        let count = Self.secondsLeft(left)
        self?.remaining = count
        do {
          try await Task.sleep(until: deadline - .seconds(count - 1), clock: .continuous)
        } catch { return }
      }
    }
  }

  func keep() {
    timer?.cancel()
    timer = nil
    rollback = nil
    remaining = 0
  }

  func cancel() {
    guard let action = rollback else { return }
    keep()
    action()
  }

  private static func secondsLeft(_ duration: Duration) -> Int {
    let parts = duration.components
    return Int(parts.seconds) + (parts.attoseconds > 0 ? 1 : 0)
  }
}
