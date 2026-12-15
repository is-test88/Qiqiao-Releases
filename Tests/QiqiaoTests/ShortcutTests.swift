import Foundation
import Testing

@testable import Qiqiao

@MainActor @Test func invalidShortcutSurvivesUntilExplicitRemoval() throws {
  let name = "local.qiqiao.shortcut." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let bad = Chord(modifier: "", letter: "?")
  let manager = Shortcut(defaults: defaults)
  defer { manager.stop() }
  let saved = [QuickAction.shelf.rawValue: bad, QuickAction.paste.rawValue: bad]
  defaults.set(try JSONEncoder().encode(saved), forKey: "quickActions.v1")
  manager.restore()
  #expect(!manager.enabled && manager.firstConflict == .paste)
  manager.retry()
  #expect(manager.conflicts.count == 2)
  manager.remove(.paste)
  #expect(manager.firstConflict == .shelf)
  manager.stop()
  #expect(manager.firstConflict == nil)
  manager.restore()
  #expect(manager.conflicts == [.shelf: bad])
  manager.remove(.shelf)
  manager.restore()
  #expect(manager.conflicts.isEmpty && !manager.enabled)
}

@MainActor @Test func systemReservationsPreventRegistration() throws {
  let chord = QuickAction.shelf.suggestion
  let reserved = ReservedShortcut(code: try #require(chord.code), flags: try #require(chord.flags))
  let manager = Shortcut(reserved: { [reserved] })
  #expect(manager.bind(.shelf, chord)?.contains("macOS") == true)
  #expect(!manager.enabled && manager.bindings.isEmpty)
  let name = "local.qiqiao.shortcut." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let unavailable = Shortcut(defaults: defaults, reserved: { nil })
  defer { unavailable.stop() }
  #expect(unavailable.bind(.shelf, chord)?.contains("重试") == true)
  unavailable.setCycling(true)
  #expect(unavailable.cycleConflict && !unavailable.enabled)
}
