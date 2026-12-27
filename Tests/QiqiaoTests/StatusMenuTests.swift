import AppKit
import Testing
@testable import Qiqiao

@MainActor @Test func statusClickRouting() {
  for divider in [false, true] {
    for wake in [false, true] {
      for bar in [false, true] {
        func route(_ flags: NSEvent.ModifierFlags, type: NSEvent.EventType? = .leftMouseUp) -> Qiqiao.Host.StatusAction {
          Qiqiao.Host.statusAction(type: type, flags: flags, divider: divider, clickForPower: wake, clickForBar: bar)
        }
        #expect(route([], type: nil) == .panel)
        #expect(route([.shift, .option], type: .rightMouseUp) == .menu)
        #expect(route([.control, .shift]) == .menu)
        #expect(route(.shift) == .nextGroup)
        #expect(route([.option, .shift]) == (divider ? .expand : .nextGroup))
        #expect(route([]) == (wake ? .wake : bar ? (divider ? .divider : .setup) : .panel))
      }
    }
  }
}

@MainActor @Test func statusPreferencesAndStaleMenu() throws {
  _ = NSApplication.shared
  let suite = "test.qiqiao.status." + UUID().uuidString
  let prefs = try #require(UserDefaults(suiteName: suite))
  defer { prefs.removePersistentDomain(forName: suite) }
  let model = Model(menuDefaults: prefs)
  model.busy = true // Exercise NSMenu targets without activating the test window.
  let host = Qiqiao.Host(model: model)
  #expect(!model.clickForPower && model.colorPowerIcon)
  model.clickForBar = true
  model.clickForPower = true
  prefs.set(false, forKey: "power.color.v1")
  #expect(!model.clickForBar)
  let reopened = Model(menuDefaults: prefs)
  #expect(reopened.clickForBar && reopened.colorPowerIcon)
  let menu = host.statusMenu()
  #expect(menu.item(withTitle: "七巧设置…")?.target === host)
  #expect(menu.items.allSatisfy { $0.submenu == nil })
  #expect(menu.items.filter { $0.view is WakeMenuTimes }.count == 1)
  model.power.protect = false
  defer { model.power.shutdown() }
  #expect(menu.item(withTitle: "保持唤醒 1 小时") == nil)
  let idle = try #require(menu.items.compactMap { $0.view as? WakeMenuTimes }.first)
  let start = try #require(idle.subviews.compactMap { $0 as? NSButton }.first { $0.tag == 60 })
  start.performClick(nil)
  #expect(model.power.active)
  let live = host.statusMenu()
  let liveTimes = try #require(live.items.compactMap { $0.view as? WakeMenuTimes }.first)
  let fifteen = try #require(liveTimes.subviews.compactMap { $0 as? NSButton }.first)
  fifteen.performClick(nil)
  let end = try #require(model.power.end)
  #expect(abs(end.timeIntervalSinceNow - 900) < 3)
  #expect(live.items.allSatisfy { $0.submenu == nil })
  #expect(live.items.first?.title.hasPrefix("停止保持唤醒（至 ") == true)
  let stop = try #require(host.statusMenu().items.first(where: { $0.identifier?.rawValue == "停止保持唤醒" }))
  try #require(model.power.start(minutes: 2, display: false))
  let replacement = model.power.sessionID
  let times = try #require(menu.items.compactMap { $0.view as? WakeMenuTimes }.first)
  let buttons = times.subviews.compactMap { $0 as? NSButton }
  #expect(buttons.map(\.tag) == Power.presetMinutes)
  try #require(buttons.first).performClick(nil)
  try #require(buttons.last).performClick(nil)
  start.performClick(nil)
  host.performMenu(stop)
  let toast = try #require(model.toolNotice.window)
  #expect(toast.isVisible && toast.sharingType == .readOnly)
  model.busy = true
  model.toolNotice.prepareForCapture()
  #expect(toast.isVisible)
  model.busy = false
  #expect(!toast.isVisible)
  #expect(model.power.sessionID == replacement && model.power.active)
  host.performMenu(try #require(host.statusMenu().items.first(where: { $0.identifier?.rawValue == "停止保持唤醒" })))
  #expect(!model.power.active)
  start.performClick(nil)
  model.toolNotice.close()
  #expect(!model.power.active)
}

@MainActor @Test func statusRefreshOnUnplugDuringStart() {
  var reads = 0
  let power = Power {
    reads += 1
    return Supply(plugged: reads == 1, percent: 90)
  }
  defer { power.shutdown() }
  var latest: String?
  power.changed = { [weak power] in latest = power?.lastReason }
  power.autoAC = true
  #expect(latest == "接电启动失败，请手动重试" && !power.active)
}

@MainActor @Test func captureKeepsOnlyPublicNotices() async throws {
  _ = NSApplication.shared
  let panel = ShotResultPanel()
  defer { panel.close() }
  panel.notice("private")
  #expect(panel.window?.sharingType == NSWindow.SharingType.none)
  panel.prepareForCapture()
  #expect(panel.window == nil)
  panel.notice("public", shareable: true)
  panel.prepareForCapture()
  try await Task.sleep(for: .milliseconds(2100))
  #expect(panel.window?.isVisible == true)
  panel.notice("replacement")
  panel.finishCapture()
  #expect(panel.window?.sharingType == NSWindow.SharingType.none)
  #expect(panel.window?.isVisible == true)
}

@MainActor @Test func pressingStatusIconLeavesWorkspaceVisible() {
  _ = NSApplication.shared
  let model = Model()
  model.hide = { Issue.record("点按图标不应关闭七巧主窗口") }
  let catalog = model.catalog
  catalog.refreshBar(apps: { [] }, authorization: { .sandbox }, scan: { _ in [] })
  // No AX handle is registered, so the synthetic target cannot press a real icon.
  let row = Target(pid: getpid(), name: "示例", detail: "", appOnly: false,
                   bundle: NSRunningApplication.current.bundleIdentifier ?? "")
  catalog.rows = [row]
  catalog.open(row, bar: true, model: model)
  #expect(model.note != "列表已更新，请重新选择" && model.note != "应用已退出，请刷新")
}

@MainActor @Test func wakeDurationsHaveFullLabelsAndTwoRowsOfDistinctTargets() {
  _ = NSApplication.shared
  var selected: Int?
  let grid = WakeMenuTimes(current: 30) { selected = $0 }
  grid.layoutSubtreeIfNeeded()
  let buttons = grid.subviews.compactMap { $0 as? NSButton }
  #expect(buttons.map(\.title) == ["15 分钟", "30 分钟", "45 分钟", "1 小时", "2 小时", "4 小时", "8 小时", "持续唤醒"])
  #expect(Set(buttons.map { $0.frame.midY }).count == 2)
  for button in buttons {
    #expect(grid.bounds.contains(button.frame) && button.frame.height >= 30)
    #expect(buttons.allSatisfy { $0 === button || !$0.frame.intersects(button.frame) })
    button.performClick(nil)
    #expect(selected == button.tag)
  }
}

@MainActor @Test func wakeStopButtonOnlyStopsTheDisplayedSession() throws {
  _ = NSApplication.shared
  let model = Model()
  model.power.protect = false
  let host = Qiqiao.Host(model: model)
  defer {
    model.power.shutdown()
    model.toolNotice.close()
  }
  func stopButton() throws -> NSButton? {
    let grid = try #require(host.statusMenu().items.compactMap { $0.view as? WakeMenuTimes }.first)
    grid.layoutSubtreeIfNeeded()
    let buttons = grid.subviews.compactMap { $0 as? NSButton }
    guard let stop = buttons.first(where: { $0.title == "停止唤醒" }) else { return nil }
    // Only the stop target acts on a click. The deadline above it is read-only.
    #expect(grid.bounds.contains(stop.frame))
    #expect(stop.frame.width >= 44 && stop.frame.height >= 28)
    #expect(grid.hitTest(NSPoint(x: stop.frame.midX, y: stop.frame.midY)) === stop)
    #expect(grid.hitTest(NSPoint(x: stop.frame.midX, y: grid.bounds.height * 0.75)) !== stop)
    #expect(buttons.allSatisfy { $0 === stop || !stop.frame.intersects($0.frame) })
    return stop
  }
  #expect(try stopButton() == nil)
  try #require(model.power.start(minutes: 0, display: false))
  let menu = host.statusMenu()
  let grid = try #require(menu.items.compactMap { $0.view as? WakeMenuTimes }.first)
  let button = try #require(grid.subviews.compactMap { $0 as? NSButton }.first { $0.title == "停止唤醒" })
  button.performClick(nil)
  #expect(!model.power.active)
  try #require(model.power.start(minutes: 15, display: false))
  button.performClick(nil)
  #expect(model.power.active)
  #expect(try stopButton() != nil)
}

@MainActor @Test func wakeMenuDisplayChoicePreservesDeadlineAndRejectsStaleActions() throws {
  _ = NSApplication.shared
  let model = Model()
  let power = model.power
  power.protect = false
  let host = Qiqiao.Host(model: model)
  defer { power.shutdown(); model.toolNotice.close() }
  func choice(_ menu: NSMenu) throws -> [NSButton] {
    let row = try #require(menu.items.compactMap { $0.view as? WakeDisplayChoice }.first)
    let buttons = row.subviews.compactMap { $0 as? NSButton }
    try #require(buttons.map(\.title) == ["允许息屏", "屏幕常亮"])
    return buttons
  }
  let idle = host.statusMenu()
  let initial = try choice(idle)
  #expect(initial.map(\.state) == [.on, .off])
  initial[1].performClick(nil)
  initial[1].performClick(nil)
  #expect(initial.map(\.state) == [.off, .on])
  #expect(!power.active && power.keepDisplay)
  let grid = try #require(idle.items.compactMap { $0.view as? WakeMenuTimes }.first)
  try #require(grid.subviews.compactMap { $0 as? NSButton }.first { $0.tag == 15 }).performClick(nil)
  let end = try #require(power.end)
  #expect(power.display)
  let live = host.statusMenu()
  let current = try choice(live)
  #expect(current.map(\.state) == [.off, .on])
  current[0].performClick(nil)
  #expect(power.active && !power.display && !power.keepDisplay)
  let updated = try #require(power.end)
  #expect(abs(updated.timeIntervalSince(end)) < 1)
  current[1].performClick(nil)
  #expect(current.map(\.state) == [.on, .off])
  #expect(power.active && !power.display)
}
