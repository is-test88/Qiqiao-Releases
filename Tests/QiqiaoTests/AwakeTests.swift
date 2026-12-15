import Foundation
import Testing

@testable import Qiqiao

private struct PickerFixture {
  let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return calendar
  }()
  func date(_ day: Int, _ hour: Int, _ minute: Int, second: Int = 0) -> Date {
    calendar.date(
      from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute, second: second)
    )!
  }
}

// The awake tab outlives the panel being dismissed. A suggestion taken when the view
// appeared used to reopen as 14 to 24 hours, and one click started that session.
@Test func awakePickerReopensWithTheNextHourInsteadOfTheStaleDefault() {
  let f = PickerFixture()
  var picker = AwakeTimePicker()
  let evening = f.date(13, 22, 40)
  #expect(picker.refresh(now: evening, calendar: f.calendar)?.end == f.date(13, 23, 40))
  // Returned from the picker, the Mac slept, and the panel reopened the next morning.
  for (now, end, hour, minute, day) in [
    (f.date(14, 9, 10), f.date(14, 10, 10), 10, 10, "今天"),
    (f.date(14, 13, 25), f.date(14, 14, 25), 14, 25, "今天"),
    (f.date(14, 23, 50), f.date(15, 0, 50), 0, 50, "明天"),
    (f.date(14, 23, 59, second: 59), f.date(15, 0, 59), 0, 59, "明天"),
  ] {
    let reopened = picker.refresh(now: now, calendar: f.calendar)
    #expect(reopened?.end == end, "wrong deadline for \(now)")
    #expect(reopened?.day(at: now, calendar: f.calendar) == day)
    // The start button sends the locked end, so it must be the time the menus show.
    #expect(picker.hour == hour && picker.minute == minute)
  }
}

@Test func awakePickerDoesNotRenewAnExpiredSuggestionToTomorrow() {
  let f = PickerFixture()
  var picker = AwakeTimePicker()
  _ = picker.refresh(now: f.date(13, 22, 40), calendar: f.calendar)
  // The picker stayed open past its suggestion. 「更新日期」 must not turn 23:40
  // into tomorrow, which the displayed day would no longer reveal.
  let afterMidnight = f.date(14, 0, 5)
  let updated = picker.refresh(now: afterMidnight, calendar: f.calendar)
  #expect(picker.hour == 1 && picker.minute == 5)
  #expect(updated?.end == f.date(14, 1, 5))
}

@Test func awakePickerKeepsTheTimeTheUserPickedAcrossReopenAndSleep() {
  let f = PickerFixture()
  var picker = AwakeTimePicker()
  let evening = f.date(13, 22, 40)
  _ = picker.refresh(now: evening, calendar: f.calendar)
  #expect(picker.pick(hour: 18, now: evening, calendar: f.calendar)?.end == f.date(14, 18, 40))
  #expect(picker.pick(minute: 30, now: evening, calendar: f.calendar)?.end == f.date(14, 18, 30))
  let morning = f.date(14, 9, 10)
  #expect(picker.refresh(now: morning, calendar: f.calendar)?.end == f.date(14, 18, 30))
  #expect(picker.hour == 18 && picker.minute == 30)
  #expect(picker.deadline?.day(at: morning, calendar: f.calendar) == "今天")
  // Once a picked time has passed it keeps its meaning: the next same time of day.
  #expect(picker.refresh(now: f.date(14, 19, 0), calendar: f.calendar)?.end == f.date(15, 18, 30))
}

@Test func awakeSwitchFromMinutesRefreshesOnlyUnchosenTime() {
  let f = PickerFixture()
  var picker = AwakeTimePicker()
  picker.reveal(now: f.date(13, 22, 40), calendar: f.calendar)
  let morning = f.date(14, 9, 10)
  picker.reveal(now: morning, calendar: f.calendar)
  #expect(picker.deadline?.end == f.date(14, 10, 10))
  picker.pick(minute: 30, now: morning, calendar: f.calendar)
  let late = f.date(14, 11, 0)
  picker.reveal(now: late, calendar: f.calendar)
  #expect(picker.deadline?.end == f.date(14, 10, 30))
  #expect(picker.deadline?.day(at: late, calendar: f.calendar) == nil)
}
