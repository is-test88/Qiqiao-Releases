import AppKit
import Testing

@testable import Qiqiao

@MainActor private final class ButtonProbe: MouseButtonInput {
  var installed = false
  var granted = true
  var available = true
  var hasConflict = false
  var denied = false
  var app = MouseButtons.Target(pid: getpid() + 1, id: "test.App")
  var changed: MouseButtons.Target?
  var sends = [pid_t]()
  var action: (@MainActor (Int) -> Bool)?
  var interrupt: (@MainActor () -> Void)?

  func start(
    perform: @escaping @MainActor (Int) -> Bool,
    interrupted: @escaping @MainActor () -> Void
  ) -> Bool {
    guard !denied else { return false }
    action = perform
    interrupt = interrupted
    installed = true
    return true
  }

  func stop() {
    action = nil
    interrupt = nil
    installed = false
  }

  func model() -> MouseButtons {
    let buttons = MouseButtons(
      input: self,
      environment: .init(
        target: {
          defer { if let next = self.changed { self.app = next } }
          return self.app
        }, permitted: { self.granted }, available: { self.available }, hasConflict: { self.hasConflict },
        send: { pid, down, up in
          #expect(down.type == .keyDown && up.type == .keyUp)
          for event in [down, up] {
            #expect(event.flags == .maskCommand)
            #expect(event.getIntegerValueField(.keyboardEventKeycode) == 8)
          }
          self.sends.append(pid)
        }))
    buttons.set(.shortcut(.copy), button: 2, app: nil)
    return buttons
  }
}

@MainActor @Test func mouseButtonsCheckTargetTwiceAndNeverSendToEditorOrSelf() {
  let probe = ButtonProbe()
  let buttons = probe.model()
  buttons.start()
  #expect(buttons.enabled)
  buttons.editing = true
  #expect(probe.action?(2) == false)
  buttons.editing = false
  probe.available = false
  #expect(probe.action?(2) == false)
  probe.available = true
  let initial = probe.app
  probe.changed = .init(pid: initial.pid + 1, id: initial.id)
  #expect(probe.action?(2) == false)
  probe.changed = nil
  probe.app = .init(pid: getpid(), id: initial.id)
  #expect(probe.action?(2) == false)
  #expect(probe.sends.isEmpty)
  probe.app = initial
  #expect(probe.action?(2) == true)
  #expect(probe.sends == [initial.pid])
  buttons.stop()
  #expect(probe.action == nil)
}

@MainActor @Test func mouseButtonsRespectAppRulesConflictsAndStopOnLastRemoval() {
  let probe = ButtonProbe()
  let buttons = probe.model()
  buttons.set(.system, button: 2, app: probe.app.id)
  buttons.start()
  #expect(probe.action?(2) == false)
  buttons.set(nil, button: 2, app: probe.app.id)
  #expect(probe.action?(2) == true)
  buttons.conflict = { $0 == .copy }
  #expect(probe.action?(2) == false)
  buttons.set(.shortcut(.copy), button: 3, app: nil)
  #expect(buttons.rules.count == 1 && probe.sends.count == 1)
  buttons.set(nil, button: 2, app: nil)
  #expect(!buttons.enabled && !probe.installed)
}

@MainActor @Test func mouseButtonsRecoverOnPermissionMosAndTapInterruption() {
  let probe = ButtonProbe()
  let buttons = probe.model()
  probe.denied = true
  buttons.start()
  #expect(!buttons.enabled)
  probe.denied = false
  for reason in 0...2 {
    buttons.start()
    #expect(buttons.enabled && probe.installed)
    if reason == 2 {
      probe.interrupt?()
    } else {
      probe.granted = reason != 0
      probe.hasConflict = reason == 1
      #expect(probe.action?(2) == false)
      buttons.start()
      probe.granted = true
      probe.hasConflict = false
    }
    #expect(!buttons.enabled && !probe.installed && probe.sends.isEmpty)
  }
  buttons.start()
  buttons.reset()
  #expect(!buttons.enabled && buttons.rules.isEmpty && !probe.installed)
}

@MainActor @Test func mouseButtonsDetectNewWindowShortcutWithoutInstallingGlobalKeys() throws {
  let suite = "MouseButtonConflict." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let shortcuts = Shortcut(
    defaults: defaults, reserved: { [] }, foreground: { "test.App" },
    registerCycleKey: { _, _, _ in {} })
  defer { shortcuts.stop() }
  let forward = MouseShortcut(code: 8, modifiers: CGEventFlags.maskAlternate.rawValue)
  let backward = MouseShortcut(
    code: 8, modifiers: CGEventFlags([.maskAlternate, .maskShift]).rawValue)
  #expect(!shortcuts.overlapsMouse(forward))
  let entry = CycleBinding(letter: "C", appsOnly: false, order: .recent)
  try #require(shortcuts.updateCycleBindings([entry]) == nil)
  #expect(shortcuts.overlapsMouse(forward))
  #expect(shortcuts.overlapsMouse(backward))
  #expect(!shortcuts.overlapsMouse(.copy))
  shortcuts.resetCycleBindings()
  #expect(!shortcuts.overlapsMouse(forward))
}
