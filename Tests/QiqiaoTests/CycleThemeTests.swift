import Foundation
import Testing

@testable import Qiqiao

struct CycleThemeTests {
  private func isolated(_ test: (UserDefaults, String) throws -> Void) throws {
    let suite = "test.cycle.theme." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    try test(defaults, suite)
  }

  @Test func oldPreferencesKeepTheirLayoutWithoutWritingNewKeys() throws {
    try isolated { (defaults, suite) throws in
      #expect(try CycleAppearance.checked(defaults) == CycleAppearance(theme: .system))
      defaults.set("icon", forKey: "windowCycle.style.v1")
      defaults.set("large", forKey: "windowCycle.size.v1")
      defaults.set(true, forKey: "windowCycle.appsOnly.v1")
      let previous = CycleAppearance(style: .icon, size: .large, appsOnly: true, theme: .clay)
      #expect(try CycleAppearance.checked(defaults) == previous)
      #expect(CycleAppearance.load(defaults) == previous)
      #expect(previous.theme == .clay && previous.delay == .instant && previous.animated)
      #expect(previous.windowScope == .all && !previous.grouped && previous.pointer == .off)
      #expect(previous.desktopScope == .all)
      #expect(defaults.persistentDomain(forName: suite)?.count == 3)
    }
  }

  @Test func everyThemeAndDelayRoundTripsWithStableTypes() throws {
    try isolated { (defaults, suite) throws in
      #expect(CycleAppearance.keys.count == 10)
      #expect(CycleDelay.allCases.map(\.rawValue) == [0, 100, 200, 400])
      #expect(Set(CycleDelay.allCases.map(\.label)).count == 4)
      #expect(Set(CycleTheme.allCases.map(\.label)).count == 3)
      for theme in CycleTheme.allCases {
        for delay in CycleDelay.allCases {
          for animated in [false, true] {
            let choice = CycleAppearance(
              style: .title, size: .compact, appsOnly: true, theme: theme,
              delay: delay, animated: animated)
            choice.save(defaults)
            #expect(try CycleAppearance.checked(defaults) == choice)
            #expect(CycleAppearance.load(defaults) == choice)
          }
        }
      }
      let saved = try #require(defaults.persistentDomain(forName: suite))
      #expect(Set(saved.keys) == Set(CycleAppearance.keys))
    }
  }

  @Test func strictReadRejectsDamageWhileRuntimePreservesEveryOtherChoice() throws {
    try isolated { (defaults, _) throws in
      let valid = CycleAppearance(
        style: .icon, size: .compact, appsOnly: true, theme: .night,
        delay: .short, animated: false, windowScope: .regular, grouped: true, pointer: .always,
        desktopScope: .offScreen)
      func reject<T>(_ field: WritableKeyPath<CycleAppearance, T>, _ key: String, _ values: [Any])
        throws
      {
        var expected = valid
        expected[keyPath: field] = CycleAppearance()[keyPath: field]
        for value in values {
          valid.save(defaults)
          defaults.removeObject(forKey: key)
          defaults.set(value, forKey: key)
          #expect(throws: CocoaError.self) { try CycleAppearance.checked(defaults) }
          #expect(CycleAppearance.load(defaults) == expected)
          #expect(throws: CocoaError.self) { try CycleAppearance.checked(defaults) }
          valid.save(defaults)
          #expect(try CycleAppearance.checked(defaults) == valid)
        }
      }
      try reject(
        \.desktopScope, "windowCycle.desktopScope.v1", [0, true, "", "All", "unknown ", "future"])
      try reject(\.pointer, "windowCycle.pointer.v1", [0, true, "", "Always", "off ", "future"])
      try reject(\.grouped, "windowCycle.grouped.v1", [0, 1, 0.0, "true", Data([1])])
      try reject(\.windowScope, "windowCycle.windowScope.v1", [0, "All", "fullScreen ", "future"])
      try reject(\.style, "windowCycle.style.v1", [42, "future"])
      try reject(\.size, "windowCycle.size.v1", ["", ["large"]])
      try reject(\.appsOnly, "windowCycle.appsOnly.v1", [1, "true"])
      try reject(\.theme, "windowCycle.theme.v1", ["Night", "night ", Data([1])])
      try reject(
        \.delay, "windowCycle.delay.v1", [true, false, 100.0, 0.0, "100", -1, 401, Int.max])
      try reject(\.animated, "windowCycle.animated.v1", [0, 1, 0.0, "false"])
    }
  }

  @Test func explicitSaveRepairsFalseInPlaceOfZeroDelay() throws {
    try isolated { (defaults, _) throws in
      defaults.set(false, forKey: "windowCycle.delay.v1")
      #expect(throws: CocoaError.self) { try CycleAppearance.checked(defaults) }
      CycleAppearance().save(defaults)
      #expect(try CycleAppearance.checked(defaults) == CycleAppearance())
    }
  }
}
