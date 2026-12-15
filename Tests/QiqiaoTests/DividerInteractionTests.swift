import AppKit
import Testing

@testable import Qiqiao

@Test func dividerInstallationDoesNotInheritAutomaticCollapse() {
  var schedule = DividerSchedule()
  for _ in 0..<2 {
    schedule.expanded(automatic: true, from: .off)
    #expect(!schedule.automatic)
    schedule.menu(tracking: true)
    schedule.menu(tracking: false)
    #expect(!schedule.ready)
    schedule.expanded(automatic: true, from: .collapsed)
    #expect(schedule.ready)
    schedule.expanded(automatic: false, from: .expanded)
    #expect(!schedule.ready)
    schedule.expanded(automatic: true, from: .expanded)
    #expect(schedule.ready)
  }
}

@Test func dividerClickRecoveryAndRepositioning() {
  #expect(DividerClick.route(.rightMouseUp, flags: [.option, .shift]) == .menu)
  #expect(DividerClick.route(.leftMouseUp, flags: .control) == .menu)
  #expect(DividerClick.route(.leftMouseUp, flags: [.control, .option, .shift]) == .menu)
  #expect(DividerClick.route(.leftMouseUp, flags: .command) == .ignore)
  #expect(DividerClick.route(.leftMouseUp, flags: [.command, .shift]) == .ignore)
  #expect(DividerClick.route(.leftMouseDragged, flags: []) == .ignore)
  #expect(DividerClick.route(.leftMouseUp, flags: [.option, .shift]) == .hold)
  #expect(DividerClick.route(.leftMouseUp, flags: .shift) == .nextSection)
  #expect(DividerClick.route(.leftMouseUp, flags: []) == .toggle)
  #expect(DividerClick.route(nil, flags: []) == .toggle)
}

@MainActor @Test func staleDividerCollapseCannotReinstallRemovedDivider() {
  let divider = BarDivider()
  var updates = 0
  divider.changed = { updates += 1 }
  divider.collapseIfExpanded()
  divider.collapseIfExpanded()
  #expect(divider.mode == .off)
  #expect(updates == 0)
}
