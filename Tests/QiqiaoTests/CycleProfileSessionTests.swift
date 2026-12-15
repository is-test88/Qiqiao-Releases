import Foundation
import Testing

@testable import Qiqiao

@MainActor @Test func cycleProfileRefreshesOnlyExistingHotkeyConsent() throws {
  let suite = "profile.integration." + UUID().uuidString
  let prefs = try #require(UserDefaults(suiteName: suite))
  defer { prefs.removePersistentDomain(forName: suite) }
  var live = Set<UInt32>()
  let shortcut = Shortcut(
    defaults: prefs, reserved: { [] }, foreground: { "example.draw" },
    registerCycleKey: { _, _, id in
      live.insert(id)
      return { live.remove(id) }
    })
  defer { shortcut.setCycling(false) }
  let editor = CycleProfileSession(defaults: prefs, changed: { shortcut.refreshCycleRules() })
  editor.open()
  var imported = CycleProfile()
  try imported.rules.add(CycleRule(bundle: "example.draw", name: "画板", pause: true))
  editor.stage(imported)
  editor.confirm()
  #expect(!shortcut.cycleRequested && live.isEmpty && prefs.object(forKey: "windowCycle.v1") == nil)
  shortcut.setCycling(true)
  #expect(shortcut.cyclePaused && live.isEmpty)
  editor.requestReset()
  editor.cancel()
  #expect(shortcut.cyclePaused && live.isEmpty)
  editor.requestReset()
  editor.confirm()
  #expect(shortcut.cycling && live.count == 2)
  editor.undo()
  #expect(shortcut.cyclePaused && live.isEmpty && shortcut.cycleRequested)
}

@MainActor @Test func cycleProfileRejectsStaleConfirmationAndStaleUndo() throws {
  let suite = "profile.stale." + UUID().uuidString
  let prefs = try #require(UserDefaults(suiteName: suite))
  defer { prefs.removePersistentDomain(forName: suite) }
  var changes = 0
  let editor = CycleProfileSession(defaults: prefs, changed: { changes += 1 })
  editor.open()
  var next = CycleProfile()
  next.appearance.theme = .night
  editor.stage(next)
  prefs.set(CycleOrder.name.rawValue, forKey: CycleOrder.key)
  editor.confirm()
  #expect(changes == 0 && !editor.error.isEmpty && editor.pending == nil)
  #expect(editor.value.order == .name && editor.value.appearance.theme == .system)
  editor.select(next.appearance)
  #expect(changes == 1 && editor.undoAvailable)
  prefs.set(CycleOrder.title.rawValue, forKey: CycleOrder.key)
  editor.undo()
  #expect(changes == 1 && !editor.undoAvailable && !editor.error.isEmpty)
  #expect(try CycleProfile.read(prefs).order == .title)
  editor.requestReset()
  editor.close()
  editor.confirm()
  #expect(!editor.editing && changes == 1)
}
