import AppKit
import Testing

@testable import Qiqiao

@MainActor @Test func dividerMouseReleaseCannotUndoDwellOrUseObsoleteWindow() throws {
  _ = NSApplication.shared
  let panel = NSPanel(
    contentRect: CGRect(x: 50, y: 50, width: 24, height: 24),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  func release(
    _ time: TimeInterval, _ flags: NSEvent.ModifierFlags = [], stale: Bool = false
  ) throws -> DividerClick {
    let event = try #require(NSEvent.mouseEvent(
      with: .leftMouseUp, location: CGPoint(x: 12, y: 12), modifierFlags: flags, timestamp: time,
      windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
    return DividerClick.resolve(
      event, window: stale ? nil : panel, mode: .expanded, blank: .ignore, layout: nil,
      left: nil, right: nil, lastHover: 10)
  }
  #expect(try release(9.95) == .ignore)
  #expect(try release(10.25) == .ignore)
  #expect(try release(10.3) == .toggle)
  #expect(try release(10.1, .option) == .hold)
  #expect(try release(10.1, .control) == .menu)
  #expect(try release(10.3, .shift, stale: true) == .ignore)
  #expect(DividerClick.resolve(
    nil, window: nil, mode: .collapsed, blank: .ignore, layout: nil, left: nil, right: nil,
    lastHover: 10) == .toggle)
}

@MainActor @Test func dividerTriggerChangesDoNotActivateOrPersistAnInstallation() throws {
  let name = "local.qiqiao.press." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let first = BarDivider(defaults: defaults)
  first.seconds = 3
  first.seconds = -1
  first.blank = .ignore
  first.hover = .deliberate
  let second = BarDivider(defaults: defaults)
  #expect(second.seconds == 3 && second.hover == .deliberate && second.blank == .ignore)
  #expect(second.mode == .off)
  second.resetTriggers()
  #expect(defaults.object(forKey: DividerPreferences.key) == nil)
  #expect(second.seconds == 0 && second.hover == .off && second.blank == .expand)
  #expect(second.mode == .off)
}
