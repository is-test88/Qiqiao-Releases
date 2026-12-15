import AppKit
import Carbon
import Testing

@testable import Qiqiao

@MainActor private final class PasteShortcutFixture {
  let key = "quickActions.v1"
  let migration = ReservedShortcut(code: UInt32(kVK_ANSI_V), flags: UInt32(shiftKey | cmdKey))
  let mouse = MouseShortcut(
    code: UInt16(kVK_ANSI_V), modifiers: CGEventFlags([.maskShift, .maskCommand]).rawValue)
  var reserved: Set<ReservedShortcut> = []
  var refused = false
  var attempts: [ReservedShortcut] = []
  var active: Set<ReservedShortcut> = []
  var rules = MouseButtonRules()

  func exercise(_ body: (Shortcut, UserDefaults) throws -> Void) throws {
    let suite = "test.paste.shortcut." + UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let manager = Shortcut(
      defaults: prefs, reserved: { self.reserved },
      registerQuickKey: { [self] code, flags, id in
        let item = ReservedShortcut(code: code, flags: flags)
        attempts.append(item)
        guard !refused, active.insert(item).inserted else { return nil }
        #expect(id == UInt32(QuickAction.paste.rawValue))
        return { [self] in
          let removed = active.remove(item)
          #expect(removed == item)
        }
      })
    manager.mouseConflict = { $0.overlapsMouseRules(self.rules) }
    defer {
      manager.stop()
      #expect(active.isEmpty)
    }
    try body(manager, prefs)
  }
}

@MainActor @Test func pasteShortcutSelectionDoesNotReplaceExistingMappingOnFailure() throws {
  let fixture = PasteShortcutFixture()
  try fixture.exercise { manager, prefs in
    manager.restore()
    #expect(manager.bindings.isEmpty && fixture.attempts.isEmpty)
    #expect(Chord.modifiers.contains("⇧⌘"))
    #expect(Chord.pasteMigration.label == "⇧⌘V")
    let old = QuickAction.paste.suggestion
    #expect(old.label == "⌥⌘V")
    let saved = try JSONEncoder().encode([QuickAction.paste.rawValue: old])
    prefs.set(saved, forKey: fixture.key)
    manager.restore()
    let previous = fixture.active
    #expect(previous.count == 1 && manager.bindings[.paste] == old)
    fixture.reserved = [fixture.migration]
    #expect(manager.bind(.paste, .pasteMigration)?.contains("macOS") == true)
    #expect(manager.bind(.paste, Chord(modifier: "⇧⌘", letter: "Q")) != nil)
    #expect(fixture.attempts.count == 1)
    fixture.reserved = []
    fixture.refused = true
    #expect(manager.bind(.paste, .pasteMigration) != nil)
    #expect(manager.bindings[.paste] == old && fixture.active == previous)
    #expect(prefs.data(forKey: fixture.key) == saved)
    fixture.refused = false
    #expect(manager.bind(.paste, .pasteMigration) == nil)
    #expect(fixture.active == [fixture.migration])
    #expect(manager.bind(.panel, .pasteMigration) != nil)
    #expect(manager.overlapsMouse(fixture.mouse))
    manager.stop()
    fixture.refused = true
    manager.restore()
    #expect(manager.conflicts[.paste] == .pasteMigration && fixture.active.isEmpty)
    fixture.refused = false
    manager.retry()
    #expect(manager.conflicts.isEmpty && manager.bindings[.paste] == .pasteMigration)
    #expect(fixture.active == [fixture.migration])
    manager.remove(.paste)
    #expect(!manager.overlapsMouse(fixture.mouse) && fixture.active.isEmpty)
  }
}

@MainActor @Test func pasteShortcutHonorsGlobalAndAppMouseRulesAndIgnoresDamagedStore() throws {
  let fixture = PasteShortcutFixture()
  try fixture.exercise { manager, prefs in
    let saved = try JSONEncoder().encode([QuickAction.paste.rawValue: Chord.pasteMigration])
    prefs.set(saved, forKey: fixture.key)
    for app: String? in [nil, "example.editor"] {
      try fixture.rules.set(.shortcut(fixture.mouse), button: 3, app: app)
      manager.restore()
      #expect(manager.conflicts[.paste] == .pasteMigration)
      #expect(manager.bind(.paste, .pasteMigration)?.contains("鼠标") == true)
      #expect(fixture.attempts.isEmpty && prefs.data(forKey: fixture.key) == saved)
      try fixture.rules.set(.system, button: 3, app: app)
    }
    try fixture.rules.set(.shortcut(.copy), button: 4, app: nil)
    #expect(!Chord.pasteMigration.overlapsMouseRules(fixture.rules))
    prefs.set(Data([0]), forKey: MouseButtonStore.key)
    let buttons = MouseButtons()
    buttons.load(prefs)
    #expect(buttons.damaged && buttons.rules.isEmpty)
    fixture.rules = buttons.rules
    manager.retry()
    #expect(manager.bindings[.paste] == .pasteMigration)
    #expect(fixture.active == [fixture.migration])
  }
}
