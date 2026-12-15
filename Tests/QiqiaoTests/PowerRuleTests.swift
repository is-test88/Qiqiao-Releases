import Foundation
import Testing

@testable import Qiqiao

@MainActor @Test func powerUnavailableDoesNotInventACOrLoseManualStop() {
  var reading: Supply?
  let power = Power(readSupply: { reading })
  defer { power.shutdown() }
  power.autoAC = true
  #expect(!power.batteryAvailable && !power.active)
  #expect(power.idleReason?.contains("暂不可用") == true)
  reading = Supply(plugged: false, percent: 87)
  power.reconcile()
  #expect(power.batteryAvailable && !power.active)
  #expect(power.idleReason?.contains("等待") == true)
  reading = Supply(plugged: true, percent: 87)
  power.reconcile()
  #expect(power.active && power.sourceAC)
  power.stop()
  reading = nil
  power.reconcile()
  #expect(!power.batteryAvailable && !power.active)
  reading = Supply(plugged: true, percent: 87)
  power.reconcile()
  #expect(power.batteryAvailable && !power.active)
  reading = nil
  power.reconcile()
  power.autoAC = false
  #expect(power.idleReason == nil)
  #expect(power.start(minutes: 1, display: false))
  #expect(power.active && !power.sourceAC)
}

@Test func manualOverrideAndLowBattery() {
  var r = PowerRules()
  let ac = Supply(plugged: true, percent: 15)
  let low = Supply(plugged: false, percent: 19)
  #expect(
    r.evaluate(ac, automatic: true, active: false, sourceAC: false, protect: true, unplug: false)
      == .start)
  #expect(
    r.evaluate(ac, automatic: true, active: false, sourceAC: false, protect: true, unplug: false)
      == .keep)
  #expect(
    r.evaluate(low, automatic: true, active: true, sourceAC: false, protect: true, unplug: false)
      == .stop)
  #expect(
    r.evaluate(ac, automatic: true, active: false, sourceAC: false, protect: true, unplug: false)
      == .start)
  #expect(
    r.evaluate(low, automatic: true, active: true, sourceAC: true, protect: false, unplug: false)
      == .stop)
}
@Test func deadlineGoesToNextDay() throws {
  var c = Calendar(identifier: .gregorian)
  c.timeZone = TimeZone(secondsFromGMT: 0)!
  let start = Date(timeIntervalSince1970: 23 * 3600 + 55 * 60)
  let time = try #require(PowerRules.deadline(hour: 0, minute: 10, now: start, calendar: c))
  #expect(time.timeIntervalSince(start) == 900)
  #expect(PowerRules.deadline(hour: 25, minute: 0) == nil)
}

@Test func durationAndDeadlineRespectDifferentClocks() {
  let wall = Date(timeIntervalSince1970: 10000)
  let instant = ContinuousClock.now
  let relative = PowerLimit.duration(instant + .seconds(3600))
  let absolute = PowerLimit.until(wall.addingTimeInterval(3600))
  #expect(
    relative.remaining(now: wall.addingTimeInterval(5000), instant: instant + .seconds(60)) == 3540)
  #expect(
    absolute.remaining(now: wall.addingTimeInterval(5000), instant: instant + .seconds(60)) == -1400
  )
  #expect(
    relative.remaining(now: wall.addingTimeInterval(-5000), instant: instant + .seconds(3601)) == -1
  )
  #expect(PowerLimit.unlimited.remaining() == nil)
}

@MainActor @Test func autoPowerDoesNotReboundOnManualStopOrModeChange() {
  var supply = Supply(plugged: true, percent: 90)
  let power = Power(readSupply: { supply })
  defer { power.shutdown() }
  power.autoAC = true
  #expect(power.active && power.sourceAC)
  #expect(power.setDisplay(true))
  #expect(power.sourceAC && power.display && power.end == nil)
  power.stop()
  power.reconcile()
  #expect(!power.active)
  supply = Supply(plugged: false, percent: 85)
  power.reconcile()
  supply = Supply(plugged: true, percent: 85)
  power.reconcile()
  #expect(power.active && power.sourceAC)
  supply = Supply(plugged: false, percent: 85)
  power.reconcile()
  #expect(!power.active && power.lastReason == "已断开电源，唤醒结束")
  power.shutdown()
  supply = Supply(plugged: true, percent: 85)
  power.reconcile()
  #expect(!power.active && !power.autoAC)
}

@MainActor @Test func batteryThresholdAndManualSession() {
  var supply = Supply(plugged: true, percent: 23)
  let power = Power(readSupply: { supply })
  defer { power.shutdown() }
  #expect(power.start(minutes: 1, display: false))
  supply = Supply(plugged: false, percent: 20)
  power.reconcile()
  #expect(power.active)
  supply = Supply(plugged: false, percent: 19)
  power.reconcile()
  #expect(!power.active && power.lastReason == "电量低于 20%，已停止")
  #expect(!power.start(minutes: 1, display: false))
  supply = Supply(plugged: true, percent: 19)
  power.unplug = true
  #expect(power.start(minutes: 1, display: false))
  supply = Supply(plugged: false, percent: 70)
  power.reconcile()
  #expect(!power.active && power.lastReason == "已断开电源，唤醒结束")
}

@MainActor @Test func replacementDoesNotInheritCancelledDeadline() async {
  let power = Power(readSupply: { Supply(plugged: true, percent: 85) })
  defer { power.shutdown() }
  let deadline = Date.now.addingTimeInterval(1.15)
  #expect(power.startUntil(deadline, display: false))
  #expect(power.setDisplay(true) && power.display && power.end == deadline)
  #expect(!power.startUntil(.distantPast, display: false))
  #expect(power.end == deadline && power.active)
  #expect(power.start(minutes: 1, display: false))
  try? await Task.sleep(for: .milliseconds(1350))
  #expect(power.active && !power.display)
}

@MainActor @Test func quickAwakeKeepsExistingShortcutAndToggles() {
  #expect(QuickAction(rawValue: 8) == .awake)
  #expect(QuickAction(rawValue: 10) == .windows)
  #expect(QuickAction.toggleAwake.suggestion.label == "⌥⌘U")
  let model = Model()
  defer { model.power.shutdown() }
  model.power.protect = false
  #expect(model.togglePower() && model.power.active)
  #expect((model.power.end?.timeIntervalSinceNow ?? 0) > 3590)
  #expect(model.togglePower() && !model.power.active)
}

@MainActor @Test func manualStopBeforeACNotificationIsStable() {
  var supply = Supply(plugged: false, percent: 75)
  let power = Power(readSupply: { supply })
  defer { power.shutdown() }
  power.autoAC = true
  #expect(power.start(minutes: 15, display: false))
  supply = Supply(plugged: true, percent: 75)
  power.stop()
  power.reconcile()
  #expect(!power.active)
}

@Test func awakeDeadlineNeverRollsOverOnDelayedClick() throws {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = .gmt
  let now = Date(timeIntervalSince1970: 23 * 3600 + 59 * 60 + 45)
  let choice = try #require(AwakeDeadline(hour: 0, minute: 1, now: now, calendar: calendar))
  #expect(choice.day(at: now, calendar: calendar) == "明天")
  #expect(choice.day(at: now.addingTimeInterval(30), calendar: calendar) == "今天")
  #expect(choice.day(at: choice.end, calendar: calendar) == nil)
  #expect(choice.day(at: choice.end.addingTimeInterval(-0.2), calendar: calendar) == nil)
  calendar.timeZone = try #require(TimeZone(secondsFromGMT: 3600))
  #expect(choice.day(at: now, calendar: calendar) == nil)
}

@Test func awakeDeadlineRejectsNonexistentLocalTime() throws {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
  let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 1)))
  #expect(AwakeDeadline(hour: 2, minute: 30, now: now, calendar: calendar) == nil)
  let valid = try #require(AwakeDeadline(hour: 3, minute: 30, now: now, calendar: calendar))
  #expect(valid.end.timeIntervalSince(now) == 5400)
}

@Test func awakeSuggestionKeepsTheActualMinuteAcrossClockChanges() throws {
  let formatter = ISO8601DateFormatter()
  for (zone, start) in [
    ("Asia/Shanghai", "2026-12-12T14:00:00Z"),
    ("America/Los_Angeles", "2026-11-01T06:00:00Z"),
    ("America/Los_Angeles", "2026-03-08T08:00:00Z"),
    ("Australia/Lord_Howe", "2026-04-04T13:00:00Z"),
    ("Australia/Lord_Howe", "2026-10-03T13:00:00Z"),
  ] {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: zone))
    let origin = try #require(formatter.date(from: start))
    var picker = AwakeTimePicker()
    for step in 0..<240 {
      let now = origin.addingTimeInterval(Double(step * 60 + 35))
      let expected = now.addingTimeInterval(3600 - 35)
      let suggestion = picker.refresh(now: now, calendar: calendar)
      let choice = try #require(suggestion)
      try #require(choice.end == expected, "Wrong occurrence at \(now) in \(zone)")
      #expect(picker.hour == calendar.component(.hour, from: expected))
      #expect(picker.minute == calendar.component(.minute, from: expected))
    }
  }
}
