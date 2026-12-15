import Foundation
import Testing

@testable import Qiqiao

@MainActor struct StatusClickTests {
  private func isolated(_ body: (UserDefaults) throws -> Void) throws {
    let suite = "test.qiqiao.status.click." + UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    try body(prefs)
  }

  @Test func legacyFallbackRequiresBooleanAndNeverMigratesOnRead() throws {
    try isolated { prefs in
      #expect(StatusClick.load(prefs) == .divider)
      prefs.set(false, forKey: "power.click.v1")
      #expect(StatusClick.load(prefs) == .panel)
      for invalid: Any in [1, "true", Data([0xff]), ["wake"]] {
        prefs.set(invalid, forKey: "power.click.v1")
        #expect(StatusClick.load(prefs) == .panel)
      }
      prefs.set(true, forKey: "power.click.v1")
      let model = Model(menuDefaults: prefs)
      #expect(model.statusClick == .divider && !model.clickForPower && model.clickForBar)
      #expect(prefs.object(forKey: StatusClick.key) == nil)
      prefs.set("unknown-future", forKey: StatusClick.key)
      let future = Model(menuDefaults: prefs)
      #expect(future.statusClick == .divider && !future.clickForPower)
      #expect(prefs.string(forKey: StatusClick.key) == "unknown-future")
      #expect(prefs.bool(forKey: "power.click.v1"))
      let broken = Data([0x01, 0x02])
      prefs.set(broken, forKey: StatusClick.key)
      #expect(Model(menuDefaults: prefs).statusClick == .divider)
      #expect(prefs.data(forKey: StatusClick.key) == broken)
      #expect(prefs.bool(forKey: "power.click.v1"))
    }
  }

  @Test func allChoicesRoundTripAndOnlyWakeEnablesLegacyShortcut() throws {
    try isolated { prefs in
      #expect(Set(StatusClick.allCases.map(\.title)).count == 9)
      #expect(StatusClick.windows.title == "多窗口截图")
      prefs.set(1, forKey: "power.click.v1")
      let model = Model(menuDefaults: prefs)
      model.statusClick = .wake
      for action in StatusClick.allCases {
        model.statusClick = action
        #expect(StatusClick.load(prefs) == action)
        #expect(prefs.string(forKey: StatusClick.key) == action.rawValue)
        let old = try #require(prefs.object(forKey: "power.click.v1") as? NSNumber)
        #expect(CFGetTypeID(old) == CFBooleanGetTypeID())
        #expect(old.boolValue == (action == .wake))
        #expect(model.clickForPower == (action == .wake))
        #expect(model.clickForBar == (action == .divider))
      }
      #expect(Model(menuDefaults: prefs).statusClick == .divider)
    }
  }

  @Test func compatibilityBindingsRefreshOnlyWhenActionChanges() throws {
    try isolated { prefs in
      let model = Model(menuDefaults: prefs)
      model.statusClick = .panel
      var changes = [StatusClick]()
      model.power.changed = { changes.append(StatusClick.load(prefs)) }
      model.clickForBar = true
      model.clickForPower = true
      model.clickForPower = true
      model.clickForBar = false
      model.clickForBar = true
      model.clickForBar = false
      model.clickForPower = true
      model.clickForPower = false
      model.statusClick = .area
      model.clickForBar = false
      model.clickForPower = false
      #expect(model.statusClick == .area)
      #expect(changes == [.divider, .wake, .divider, .panel, .wake, .panel, .area])
    }
  }

  @Test func launchPreferencesUseTheSameSuiteOrExplicitInstance() throws {
    try isolated { prefs in
      prefs.set(true, forKey: "launch.wake.v1")
      let model = Model(menuDefaults: prefs)
      #expect(!model.editingStartup && model.launch.wake)
      model.launch.wake = false
      #expect(!prefs.bool(forKey: "launch.wake.v1"))
      try isolated { other in
        let injected = LaunchOptions(defaults: other)
        let custom = Model(menuDefaults: prefs, launchOptions: injected)
        #expect(custom.launch === injected)
        custom.launch.wake = true
        custom.statusClick = .mouse
        #expect(other.bool(forKey: "launch.wake.v1") && !prefs.bool(forKey: "launch.wake.v1"))
        #expect(StatusClick.load(prefs) == .mouse && StatusClick.load(other) == .divider)
      }
    }
  }

  @Test func menuBarOwnsTheClickChoiceAfterRestart() throws {
    try isolated { prefs in
      for strip in [false, true] {
        prefs.set(strip, forKey: "bar.popover.v1")
        for action in StatusClick.allCases {
          action.save(prefs)
          let restored = Model(menuDefaults: prefs)
          #expect(restored.statusClick == (action == .menu ? .menu : .divider))
          #expect(restored.useBarPopover == strip)
          #expect(StatusClick.load(prefs) == action)
        }
      }
    }
  }
}
