import Foundation

private extension AwakeDeadline {
  // Keep the exact occurrence. A 30-minute clock rollback can put two
  // occurrences of the suggested wall time between now and the next hour.
  init?(suggestionAfter now: Date, calendar: Calendar) {
    guard let minute = calendar.dateInterval(of: .minute, for: now.addingTimeInterval(3600))
    else { return nil }
    end = minute.start
    timeZone = calendar.timeZone
  }
}

/// State of the「到指定时分」picker. The suggestion is taken each time the picker is
/// resolved, not when the view first appears. The awake tab outlives the panel being
/// dismissed, so a picker opened hours later or after a sleep must not default to tomorrow.
/// A time the user picked is kept until the view is rebuilt.
struct AwakeTimePicker: Equatable {
  private(set) var hour = 0
  private(set) var minute = 0
  /// Locked together with the displayed hour and minute. Nil until resolved, or when the
  /// time does not exist today or tomorrow.
  private(set) var deadline: AwakeDeadline?
  private var picked = false

  /// The same minute in the next hour. Both parts come from one real instant.
  static func suggested(
    now: Date = .now, calendar: Calendar = .current
  ) -> (hour: Int, minute: Int) {
    let next = now.addingTimeInterval(3600)
    return (calendar.component(.hour, from: next), calendar.component(.minute, from: next))
  }

  // Switching from minutes reveals a suggestion for the first time, possibly after sleep.
  // A manually picked, expired date still requires explicit reconfirmation.
  mutating func reveal(now: Date = .now, calendar: Calendar = .current) {
    if !picked { refresh(now: now, calendar: calendar) }
  }

  /// Resolves the deadline again. An unpicked time becomes a fresh suggestion, so an
  /// expired lock never renews the suggestion it was made from.
  @discardableResult
  mutating func refresh(
    now: Date = .now, calendar: Calendar = .current
  ) -> AwakeDeadline? {
    if !picked {
      (hour, minute) = Self.suggested(now: now, calendar: calendar)
      deadline = AwakeDeadline(suggestionAfter: now, calendar: calendar)
      return deadline
    }
    deadline = AwakeDeadline(hour: hour, minute: minute, now: now, calendar: calendar)
    return deadline
  }

  @discardableResult
  mutating func pick(hour: Int, now: Date = .now, calendar: Calendar = .current) -> AwakeDeadline? {
    picked = true
    self.hour = hour
    deadline = AwakeDeadline(hour: hour, minute: minute, now: now, calendar: calendar)
    return deadline
  }

  @discardableResult
  mutating func pick(
    minute: Int, now: Date = .now, calendar: Calendar = .current
  ) -> AwakeDeadline? {
    picked = true
    self.minute = minute
    deadline = AwakeDeadline(hour: hour, minute: minute, now: now, calendar: calendar)
    return deadline
  }
}
