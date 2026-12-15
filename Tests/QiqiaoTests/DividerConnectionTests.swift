import AppKit
import Testing

@testable import Qiqiao

@MainActor private final class DividerFixture: NSObject {
  private var windows: [NSWindow] = []
  let button = NSButton(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
  let anchor = NSButton(frame: NSRect(x: 0, y: 0, width: 24, height: 24))

  static func make() -> DividerFixture {
    _ = NSApplication.shared
    let fixture = DividerFixture()
    for button in [fixture.button, fixture.anchor] {
      fixture.newWindow(for: button)
      fixture.bind(button)
    }
    return fixture
  }

  @objc private func click(_ sender: NSButton) { Issue.record("意外触发按钮") }

  func bind(_ button: NSButton) {
    button.target = self
    button.action = #selector(click(_:))
  }

  var interactive: Bool {
    [button, anchor].allSatisfy { $0.target === self && $0.action == #selector(click(_:)) }
  }

  var connection: DividerConnection { DividerConnection(button: button, anchor: anchor) }

  func newWindow(for button: NSButton) {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 24, height: 24),
      styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    windows.append(window)
    button.removeFromSuperview()
    window.contentView?.addSubview(button)
  }

  func close() { for window in windows { window.close() } }
}

@MainActor @Test func dividerHiddenWindowsKeepConnectionAndReplacementsRepair() throws {
  let f = DividerFixture.make()
  defer { f.close() }
  let first = f.connection
  #expect(first.decision(previous: nil, interactive: f.interactive, settled: false) == .repair)
  for button in [f.button, f.anchor] {
    let window = try #require(button.window)
    #expect(!window.isVisible)
    button.isHidden = true
    #expect(f.connection.decision(previous: first, interactive: f.interactive, settled: true) == .ready)
    button.isHidden = false
  }

  for button in [f.button, f.anchor] {
    let previous = f.connection
    let old = try #require(button.window)
    f.newWindow(for: button)
    let current = try #require(button.window)
    #expect(old !== current)
    #expect(current.frame == old.frame)
    let moved = f.connection
    #expect(moved.decision(previous: previous, interactive: f.interactive, settled: true) == .repair)
    #expect(moved.decision(previous: moved, interactive: f.interactive, settled: true) == .ready)

    let replacement = NSButton(frame: button.frame)
    f.bind(replacement)
    current.contentView?.addSubview(replacement)
    try #require(replacement.window === current)
    let changed = button === f.button
      ? DividerConnection(button: replacement, anchor: f.anchor)
      : DividerConnection(button: f.button, anchor: replacement)
    #expect(changed.decision(previous: moved, interactive: true, settled: true) == .repair)
  }
}

@MainActor @Test func dividerLostActionsAndDetachedControlsHaveOneRepairOpportunity() throws {
  let f = DividerFixture.make()
  defer { f.close() }
  let previous = f.connection
  func unavailable(_ connection: DividerConnection, interactive: Bool) {
    #expect(connection.decision(previous: previous, interactive: interactive, settled: false) == .repair)
    #expect(connection.decision(previous: connection, interactive: interactive, settled: true) == .remove)
  }
  for button in [f.button, f.anchor] {
    button.action = nil
    unavailable(f.connection, interactive: f.interactive)
    f.bind(button)
    button.target = nil
    unavailable(f.connection, interactive: f.interactive)
    f.bind(button)
    let view = try #require(button.superview)
    button.removeFromSuperview()
    unavailable(f.connection, interactive: f.interactive)
    view.addSubview(button)
    #expect(f.connection.decision(previous: previous, interactive: f.interactive, settled: true) == .ready)
  }
  unavailable(DividerConnection(button: nil, anchor: f.anchor), interactive: true)
  unavailable(DividerConnection(button: f.button, anchor: nil), interactive: true)
  unavailable(DividerConnection(button: nil, anchor: nil), interactive: true)
}

@MainActor @Test func dividerDwellCancelsAndCoalescesUntilItFires() async throws {
  let dwell = DividerDwell()
  defer { dwell.cancel() }
  var events: [String] = []
  dwell.move(eligible: true, delay: .zero) { events.append("cancelled") }
  dwell.cancel()
  dwell.move(eligible: true, delay: .zero) { events.append("left") }
  dwell.move(eligible: false, delay: .zero) { events.append("ineligible") }

  let start = ContinuousClock.now
  let delay = Duration.milliseconds(50)
  dwell.move(eligible: true, delay: delay) {
    #expect(start.duration(to: .now) >= delay)
    events.append("first")
  }
  for _ in 0..<20 {
    dwell.move(eligible: true, delay: .zero) { events.append("duplicate") }
  }
  #expect(events.isEmpty)
  let deadline = start.advanced(by: .seconds(5))
  while !events.contains("first") && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  try #require(events == ["first"])
  dwell.move(eligible: true, delay: .milliseconds(30)) { events.append("next") }
  while !events.contains("next") && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(events == ["first", "next"])
}

@MainActor @Test func dividerAttachmentDetectsReparentingWithoutInterceptingClicks() {
  let fixture = DividerFixture.make()
  defer { fixture.close() }
  let observer = DividerAttachment(frame: .zero)
  fixture.button.addSubview(observer)
  var transitions = 0
  observer.changed = { transitions += 1 }
  fixture.newWindow(for: fixture.button)
  #expect(transitions > 0)
  #expect(observer.window === fixture.button.window)
  #expect(observer.hitTest(.zero) == nil)
  observer.changed = nil
  let before = transitions
  observer.removeFromSuperview()
  #expect(transitions == before)
}
