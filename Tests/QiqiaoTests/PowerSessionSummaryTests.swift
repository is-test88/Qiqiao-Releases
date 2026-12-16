import Foundation
import Testing

@testable import Qiqiao

@MainActor @Test func wakeSummaryDistinguishesACFromManualAndLaunch() throws {
  var sample = Supply(plugged: true, percent: 75)
  let power = Power(readSupply: { sample })
  defer { power.shutdown() }
  power.autoAC = true
  try #require(power.active && power.sourceAC)
  #expect(power.sessionSummary == "接电自动开启 · 拔电时结束")
  #expect(power.selectedMinutes == nil)
  #expect(power.idleReason == nil)
  try #require(power.start(minutes: 0, display: false))
  #expect(power.selectedMinutes == 0)
  #expect(power.sessionSummary == "手动开启 · 持续唤醒")
  sample = Supply(plugged: false, percent: 75)
  power.reconcile()
  #expect(power.active && !power.sourceAC)
  power.stop()
  #expect(power.sessionSummary.isEmpty)
  power.startOnLaunch()
  #expect(power.sessionSummary.hasPrefix("至 "))
  #expect(power.sessionSummary.hasSuffix("启动时开启"))
  try #require(power.start(minutes: 30, display: false))
  #expect(power.sessionSummary.hasSuffix("手动开启"))
  #expect(power.selectedMinutes == 30)
}

@MainActor @Test func wakeStopDuringMissingReadingRequiresObservedReconnect() throws {
  var supply: Supply? = Supply(plugged: false, percent: 78)
  let power = Power(readSupply: { supply })
  defer { power.shutdown() }
  power.autoAC = true
  try #require(power.start(minutes: 15, display: false))
  supply = nil
  power.stop()
  supply = Supply(plugged: true, percent: 78)
  power.reconcile()
  #expect(!power.active)
  supply = Supply(plugged: false, percent: 78)
  power.reconcile()
  supply = Supply(plugged: true, percent: 78)
  power.reconcile()
  #expect(power.active && power.sourceAC)
}

@MainActor @Test func wakeCutoffShowsNextDateAcrossNewYear() {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = .gmt
  let end = Date(timeIntervalSince1970: 300)
  #expect(Power.cutoff(end, now: end.addingTimeInterval(-600), calendar: calendar) == "1月1日 00:05")
  #expect(Power.cutoff(end, now: end.addingTimeInterval(-30), calendar: calendar) == "00:05")
}

@MainActor @Test func wakeDisplayChangeDoesNotForgetUnplugRuleDuringMissingReading() throws {
  var supply: Supply? = Supply(plugged: true, percent: 78)
  let power = Power(readSupply: { supply })
  defer { power.shutdown() }
  power.unplug = true
  try #require(power.start(minutes: 0, display: false))
  #expect(power.sessionSummary == "手动开启 · 拔电时结束")
  supply = nil
  try #require(power.setDisplay(true))
  supply = Supply(plugged: false, percent: 78)
  power.reconcile()
  #expect(!power.active && power.lastReason == "已断开电源，唤醒结束")
}
