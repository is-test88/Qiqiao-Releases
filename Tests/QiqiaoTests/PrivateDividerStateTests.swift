import CoreGraphics
import Testing

@testable import Qiqiao

private func stateLayout(hidden: Bool = false, obscured: Bool = false) -> PrivateDividerLayout {
  let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
  func button(endingAt end: CGFloat, width: CGFloat = 24) -> CGRect {
    CGRect(x: end - width, y: 868, width: width, height: 32)
  }
  return PrivateDividerLayout(
    inner: button(endingAt: obscured ? 720 : 1080, width: hidden ? screen.width : 24),
    outer: BarLayout(divider: button(endingAt: 1170), anchor: button(endingAt: 1240), screen: screen),
    left: CGRect(x: 0, y: 872, width: 620, height: 28),
    right: CGRect(x: 820, y: 872, width: 620, height: 28))
}

@MainActor @Test func privateDividerHidesOnlyAfterInstallationAndVisiblePlacement() throws {
  let state = PrivateDividerState()
  let visible = stateLayout()
  try #require(visible.valid(hidden: false))
  #expect(state.mode == .off)
  #expect(state.verify(outer: .off, connected: false, layout: nil))
  #expect(!state.hide(layout: visible))
  state.reveal()
  #expect(state.mode == .off)
  state.installed()
  for layout: PrivateDividerLayout? in [nil, stateLayout(obscured: true), stateLayout(hidden: true)] {
    #expect(state.verify(outer: .expanded, connected: true, layout: layout))
    #expect(!state.hide(layout: layout))
    #expect(state.mode == .expanded)
  }
  try #require(state.hide(layout: visible))
  state.installed()
  #expect(!state.hide(layout: visible))
  #expect(state.mode == .collapsed)
  state.reveal()
  #expect(state.mode == .expanded)
}

@MainActor @Test func privateDividerRemainsProtectedWhenOrdinarySectionReopens() throws {
  let state = PrivateDividerState()
  let hidden = stateLayout(hidden: true)
  try #require(hidden.valid(hidden: true))
  state.installed()
  try #require(state.hide(layout: stateLayout()))
  for layout: PrivateDividerLayout? in [nil, stateLayout(obscured: true), stateLayout()] {
    #expect(state.verify(outer: .collapsed, connected: true, layout: layout))
    #expect(state.mode == .collapsed)
    #expect(state.verify(outer: .expanded, connected: true, layout: hidden))
    #expect(state.mode == .collapsed)
  }
}

@MainActor @Test func privateDividerRevealsIfRestoreControlBecomesUnreachable() throws {
  let state = PrivateDividerState()
  state.installed()
  let obscured = stateLayout(hidden: true, obscured: true)
  try #require(!obscured.valid(hidden: true))
  for layout: PrivateDividerLayout? in [nil, obscured, stateLayout()] {
    try #require(state.hide(layout: stateLayout()))
    #expect(!state.verify(outer: .expanded, connected: true, layout: layout))
    #expect(state.mode == .expanded)
    #expect(state.verify(outer: .expanded, connected: true, layout: nil))
    #expect(state.mode == .expanded)
  }
}

@MainActor @Test(arguments: [false, true])
func privateDividerDisconnectionRequiresExplicitReinstallation(hidden: Bool) throws {
  let state = PrivateDividerState()
  for (outer, connected) in [(DividerMode.collapsed, false), (.expanded, false), (.off, true)] {
    state.installed()
    if hidden { try #require(state.hide(layout: stateLayout())) }
    #expect(!state.verify(outer: outer, connected: connected, layout: stateLayout(hidden: hidden)))
    #expect(state.mode == .off)
    #expect(state.verify(outer: .expanded, connected: true, layout: stateLayout()))
    #expect(!state.hide(layout: stateLayout()))
    #expect(state.mode == .off)
    state.installed()
    #expect(state.mode == .expanded)
    try #require(state.hide(layout: stateLayout()))
    state.remove()
    state.remove()
    #expect(state.mode == .off)
  }
}
