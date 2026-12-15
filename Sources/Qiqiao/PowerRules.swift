import Foundation
import IOKit.ps

struct Supply: Equatable {
  let plugged: Bool
  let percent: Int?
  static func read() -> Self? {
    guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
      let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
    else { return nil }
    for source in sources {
      guard
        let info = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue()
          as? [String: Any],
        info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
        let state = info[kIOPSPowerSourceStateKey] as? String
      else { continue }
      var level: Int?
      if let capacity = info[kIOPSMaxCapacityKey] as? Int, capacity > 0,
        let current = info[kIOPSCurrentCapacityKey] as? Int
      {
        level = current * 100 / capacity
      }
      return Self(plugged: state == kIOPSACPowerValue, percent: level)
    }
    return nil
  }
}
struct PowerRules {
  enum Action { case start, stop, keep }
  var lastPlugged: Bool?
  mutating func evaluate(
    _ supply: Supply, automatic: Bool, active: Bool, sourceAC: Bool, protect: Bool, unplug: Bool
  ) -> Action {
    let rising = lastPlugged != true && supply.plugged
    defer { lastPlugged = supply.plugged }
    if active && protect && !supply.plugged && (supply.percent ?? 100) < 20 { return .stop }
    if active && !supply.plugged && (sourceAC || (unplug && lastPlugged == true)) { return .stop }
    if automatic && !active && rising { return .start }
    return .keep
  }
  static func deadline(hour: Int, minute: Int, now: Date = Date(), calendar: Calendar = .current)
    -> Date?
  {
    guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
    return calendar.nextDate(
      after: now, matching: DateComponents(hour: hour, minute: minute, second: 0),
      matchingPolicy: .nextTime)
  }
}

/// Resolve once when the user picks a time. A later click must not silently
/// extend a session to tomorrow, or change the displayed time across a DST gap.
struct AwakeDeadline: Equatable {
  let end: Date
  let timeZone: TimeZone

  init?(hour: Int, minute: Int, now: Date = .now, calendar: Calendar = .current) {
    guard let next = PowerRules.deadline(hour: hour, minute: minute, now: now, calendar: calendar),
      calendar.component(.hour, from: next) == hour,
      calendar.component(.minute, from: next) == minute,
      next.timeIntervalSince(now) <= 90_000 else { return nil }
    end = next
    timeZone = calendar.timeZone
  }

  func day(at now: Date, calendar: Calendar = .current) -> String? {
    guard calendar.timeZone == timeZone, end.timeIntervalSince(now) >= 1,
      end.timeIntervalSince(now) <= 90_000 else { return nil }
    if calendar.isDate(end, inSameDayAs: now) { return "今天" }
    if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
      calendar.isDate(end, inSameDayAs: tomorrow) { return "明天" }
    return nil
  }
}
