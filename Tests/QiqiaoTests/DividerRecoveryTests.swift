import Foundation
import Testing

@testable import Qiqiao

private func layout(x: CGFloat = -120, width: CGFloat = 1728, dy: CGFloat = 0) -> BarLayout {
  BarLayout(
    divider: CGRect(x: x - width, y: 875 + dy, width: width, height: 25),
    anchor: CGRect(x: -100, y: 875, width: 24, height: 25),
    screen: CGRect(x: -1600, y: 0, width: 1600, height: 900))
}

@Test func dividerRecoversOnceAfterLateDisplacement() {
  #expect(DividerSchedule.check(layout(), width: 1600) == .keep)
  let bad: [BarLayout?] = [
    nil, layout(x: -70), layout(x: -1580), layout(dy: -8),
    layout(width: 1599), layout(width: 24),
  ]
  for sample in bad {
    let result = DividerSchedule.check(sample, width: 1600)
    #expect(result == .expand(automatic: false))
    var schedule = DividerSchedule()
    if case .expand(let automatic) = result { schedule.expanded(automatic: automatic) }
    schedule.menu(tracking: true)
    schedule.menu(tracking: false)
    #expect(!schedule.ready)
    schedule.expanded(automatic: true)
    #expect(schedule.ready)
  }
}

@Test func dividerGuardsHoverDragAndNestedMenus() {
  let bar = layout(width: 24)
  let clear = CGPoint(x: -150, y: 800)
  var schedule = DividerSchedule()
  schedule.expanded(automatic: true)
  #expect(schedule.expiry(layout: bar, pointer: clear, dragging: false) == .collapse)
  for point in [CGPoint(x: -130, y: 885), CGPoint(x: -85, y: 900), CGPoint(x: -800, y: 880)] {
    #expect(schedule.expiry(layout: bar, pointer: point, dragging: false) == .wait)
  }
  #expect(schedule.expiry(layout: bar, pointer: clear, dragging: true) == .wait)
  #expect(schedule.expiry(layout: nil, pointer: clear, dragging: false) == .cancel)
  schedule.menu(tracking: true)
  schedule.menu(tracking: true)
  schedule.menu(tracking: false)
  #expect(schedule.expiry(layout: bar, pointer: clear, dragging: false) == .cancel)
  schedule.menu(tracking: false)
  #expect(schedule.expiry(layout: bar, pointer: clear, dragging: false) == .collapse)
  schedule.expanded(automatic: false)
  schedule.menu(tracking: false)
  #expect(schedule.expiry(layout: bar, pointer: clear, dragging: false) == .cancel)
}

@Test func dividerRejectsBothWindowsDriftingOffMenuRow() {
  let bar = layout()
  let moved = BarLayout(
    divider: bar.divider.offsetBy(dx: 0, dy: -100), anchor: bar.anchor.offsetBy(dx: 0, dy: -100),
    screen: bar.screen)
  #expect(!moved.safe)
}

@Test func dividerResumesOnlyAfterLeavingOtherIcons() {
  let bar = layout(width: 24)
  let icon = CGPoint(x: -800, y: 880)
  let clear = CGPoint(x: -800, y: 700)
  var schedule = DividerSchedule()
  schedule.expanded(automatic: true)
  #expect(schedule.expiry(layout: bar, pointer: icon, dragging: false, waited: 29) == .wait)
  #expect(schedule.expiry(layout: bar, pointer: icon, dragging: false, waited: 30) == .cancel)
  #expect(schedule.expiry(layout: bar, pointer: clear, dragging: false, waited: 1) == .restart)
  schedule.expanded(automatic: false)
  #expect(schedule.expiry(layout: bar, pointer: clear, dragging: false, waited: 1) == .cancel)
}

@Test func dividerHiddenExpiryResumesOnceAndRechecksPointer() {
  var schedule = DividerSchedule()
  schedule.expanded(automatic: true)
  let bar = layout(width: 24)
  for _ in 0..<2 {
    let parked = schedule.deferIfHidden(true)
    #expect(parked)
    let first = schedule.takePendingCollapse()
    let duplicate = schedule.takePendingCollapse()
    #expect(first && !duplicate)
    #expect(schedule.expiry(layout: bar, pointer: CGPoint(x: -800, y: 890), dragging: false) == .wait)
    #expect(schedule.expiry(layout: bar, pointer: .zero, dragging: true) == .wait)
    #expect(schedule.expiry(layout: bar, pointer: .zero, dragging: false) == .collapse)
  }
}

@Test func dividerHiddenExpiryCannotOutliveMenuHoldOrReconfiguration() {
  var schedule = DividerSchedule()
  for action in 0..<5 {
    schedule.expanded(automatic: true)
    let parked = schedule.deferIfHidden(true)
    #expect(parked)
    switch action {
    case 0:
      schedule.menu(tracking: true)
      let duringMenu = schedule.deferIfHidden(true)
      #expect(!duringMenu)
      schedule.menu(tracking: false)
    case 1: schedule.expanded(automatic: false)
    case 2: schedule.expanded(automatic: true, from: .off)
    case 3: schedule.resetWait()
    default: schedule.expanded(automatic: true)
    }
    let stale = schedule.takePendingCollapse()
    #expect(!stale)
    let visible = schedule.deferIfHidden(false)
    #expect(!visible)
  }
}

@Test func dividerHidesOnlySelectedApplications() {
  let items = ["com.apple.controlcenter", "app.one", "app.two", "app.owner"]
  let plan = BarVisibilityPlan(running: items,
    hidden: ["APP.ONE", "app.owner", "com.apple.controlcenter"], owner: "app.owner")
  #expect(plan?.hasTargets == true)
  #expect(BarVisibilityPlan(running: items, hidden: ["offline"], owner: "app.owner")?.hasTargets == false)
  #expect(BarVisibilityPlan(running: items, hidden: ["com.apple.controlcenter"], owner: "app.owner") == nil)
  #expect(plan?.allowed == ["app.owner", "app.two", "com.apple.controlcenter"])
  #expect(BarVisibilityPlan(running: items, hidden: [], owner: "app.owner") == nil)
  #expect(!layout(width: 24).containsBlank(CGPoint(x: -138, y: 888), left: nil, right: nil))
}

@Test func barVisibilityChecksTheRunningCopyPath() {
  for path in ["/Applications/工具.app", "/Applications/工具/助手.app", "/System/Applications/日历.app"] {
    #expect(!BarVisibilityPlan.needsApplicationsFolder(URL(fileURLWithPath: path)))
  }
  for path in ["/Users/example/Applications/工具.app", "/Users/example/.tools/工具.app",
               "/Applications-old/工具.app", "/Applications/../tmp/工具.app"] {
    #expect(BarVisibilityPlan.needsApplicationsFolder(URL(fileURLWithPath: path)))
  }
}

@Test func ungroupedStatusItemMustSurviveBeforeCollapse() throws {
  let plan = try #require(BarVisibilityPlan(running: ["target", "other"], hidden: ["Target"], owner: "host"))
  let outside = URL(fileURLWithPath: "/tmp/Test.app")
  let installed = URL(fileURLWithPath: "/Applications/Test.app")
  #expect(plan.protectsItem(bundle: "target", location: outside))
  #expect(plan.protectsItem(bundle: "other", location: installed))
  #expect(!plan.protectsItem(bundle: "other", location: outside))
  #expect(!plan.protectsItem(bundle: "late", location: installed))
  #expect(!plan.protectsItem(bundle: nil, location: nil))
  #expect(BarVisibilityPlan(running: ["target"], hidden: ["Target"], owner: "host", always: ["target"]) == nil)
}

@Test func compactExpiryIgnoresHoverButProtectsClicksMenusAndMoves() {
  var schedule = DividerSchedule()
  schedule.expanded(automatic: true)
  #expect(schedule.compactExpiry(pressed: false, movingItem: false) == .collapse)
  #expect(schedule.compactExpiry(pressed: true, movingItem: false) == .wait)
  #expect(schedule.compactExpiry(pressed: false, movingItem: true) == .wait)
  #expect(schedule.compactExpiry(pressed: false, movingItem: false) == .collapse)
  schedule.menu(tracking: true)
  #expect(schedule.compactExpiry(pressed: false, movingItem: false) == .wait)
  schedule.menu(tracking: false)
  #expect(schedule.compactExpiry(pressed: false, movingItem: false) == .collapse)
  schedule.expanded(automatic: false)
  #expect(schedule.compactExpiry(pressed: false, movingItem: false) == .cancel)
}

@MainActor @Test func compactExpiryDoesNotRestartTheThreeSecondDelay() async {
  var schedule = DividerSchedule()
  schedule.expanded(automatic: true)
  let start = ContinuousClock.now
  var ticks = [Duration]()
  await DividerSchedule.timer(after: 3, retryInterval: .milliseconds(125)) { tick in
    ticks.append(start.duration(to: .now))
    return schedule.compactExpiry(pressed: tick == 0, movingItem: false) == .wait
  }.value
  #expect(ticks.count == 2)
  #expect(ticks.first.map { $0 >= .seconds(3) } == true)
  #expect(ticks.last.map { $0 < .seconds(5) } == true)
}
