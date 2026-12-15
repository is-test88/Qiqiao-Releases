import Foundation
import Testing

@testable import Qiqiao

@Test func historyLifetimeBoundaries() {
  var item = Clip(parts: [], title: "sample", source: "fixture", size: 0)
  let original = item
  item.pinned = true
  for period in (0...365).compactMap(HistoryLifetime.init(rawValue:)) {
    let now = original.created.addingTimeInterval(Double(period.rawValue) * 86400)
    #expect(period.affected([original, item], now: now.addingTimeInterval(-1)) == 0)
    #expect(period.affected([original, item], now: now) == (period == .unlimited ? 0 : 1))
  }
  #expect(HistoryLifetime.unlimited.deadline(original.created) == .distantFuture)
}

@Test func historyLifetimeExistingInstall() throws {
  let name = "qiqiao-lifetime-" + UUID().uuidString
  let prefs = try #require(UserDefaults(suiteName: name))
  defer { prefs.removePersistentDomain(forName: name) }
  #expect(HistoryLifetime.load(prefs) == .month)
  prefs.set(999, forKey: HistoryLifetime.key)
  #expect(HistoryLifetime.load(prefs) == .month)
  for period in (0...365).compactMap(HistoryLifetime.init(rawValue:)) {
    prefs.set(period.rawValue, forKey: HistoryLifetime.key)
    #expect(HistoryLifetime.load(prefs) == period)
  }
}

@Test func historyWarnsAtEitherCapacityLimit() {
  let small = Clip(parts: [], title: "sample", source: "fixture", size: 1)
  var history = History(entries: Array(repeating: small, count: History.capacity * 9 / 10 - 1))
  #expect(!history.nearCapacity)
  history.entries.append(small)
  #expect(history.nearCapacity)
  history.entries = [Clip(parts: [], title: "fixture", source: "fixture", size: History.byteLimit * 9 / 10 - 1)]
  #expect(!history.nearCapacity)
  history.entries.append(small)
  #expect(history.nearCapacity)
}

@Test func everyRetentionDayIsReachable() {
  let stops = ScaleStops(values: HistoryLifetime.marks)
  for day in 1...365 {
    #expect(stops.value(at: stops.position(day)) == day)
  }
  #expect(stops.value(at: -1) == 1)
  #expect(stops.value(at: 7) == 365)
  #expect(HistoryLifetime(rawValue: -1) == nil)
  #expect(HistoryLifetime(rawValue: 366) == nil)
}
