import Foundation
import Testing

@testable import Qiqiao

struct DividerPreferencesTests {
  private func isolated(_ body: (UserDefaults, String) throws -> Void) throws {
    let suite = "test.divider.preferences." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    try body(defaults, suite)
  }

  @Test func missingSettingsUseSafeDefaultsWithoutWriting() throws {
    try isolated { defaults, suite in
      #expect(DividerBlankAction.allCases.map(\.title) == ["展开", "保持展开", "不响应"])
      #expect(DividerPreferences.load(defaults) == DividerPreferences(blank: .expand, hover: .off, seconds: 0))
      #expect(defaults.persistentDomain(forName: suite)?.isEmpty != false)
    }
  }

  @Test func everyChoiceRoundTripsWithoutRuntimeStateOrExtraKeys() throws {
    try isolated { defaults, suite in
      for blank in DividerBlankAction.allCases {
        for hover in DividerHover.allCases {
          for seconds in [0, 3, 5, 10, 30] {
            let choice = DividerPreferences(blank: blank, hover: hover, seconds: seconds)
            choice.save(defaults)
            #expect(DividerPreferences.load(defaults) == choice)
          }
        }
      }
      DividerPreferences(blank: .ignore, hover: .deliberate, seconds: 30).save(defaults)
      let stored = try #require(defaults.persistentDomain(forName: suite))
      #expect(Array(stored.keys) == ["bar.divider.preferences.v1"])
      let data = try #require(stored[DividerPreferences.key] as? Data)
      #expect(String(decoding: data, as: UTF8.self) ==
        #"{"blank":"ignore","hover":1500,"seconds":30,"version":1}"#)
    }
  }

  @Test func damagedOrNewerSettingsFallBackAsAUnitWithoutRewriting() throws {
    try isolated { defaults, _ in
      let key = DividerPreferences.key
      let text = #"{"blank":"hold","hover":600,"seconds":5,"version":1}"#
      defaults.set(Data(text.utf8), forKey: key)
      #expect(DividerPreferences.load(defaults) == DividerPreferences(blank: .hold, hover: .normal, seconds: 5))
      for (from, to) in [
        (#""version":1"#, #""version":2"#),
        (#""blank":"hold""#, #""blank":"Hold""#),
        (#""hover":600,"#, ""),
        (#""hover":600"#, #""hover":500"#),
        (#""hover":600"#, #""hover":600.0"#),
        (#""hover":600"#, #""hover":false"#),
        (#""seconds":5"#, #""seconds":5,"seconds":5"#),
        (#""seconds":5"#, #""seconds":-1"#),
        (#""seconds":5"#, #""seconds":15"#),
        (#""seconds":5"#, #""seconds":"5""#),
        (#""seconds":5"#, #""seconds":null"#),
        (#""seconds":5"#, #""mode":"collapsed","seconds":5"#),
      ] {
        let changed = text.replacingOccurrences(of: from, with: to)
        try #require(changed != text)
        let bytes = Data(changed.utf8)
        defaults.set(bytes, forKey: key)
        #expect(DividerPreferences.load(defaults) == DividerPreferences())
        #expect(defaults.data(forKey: key) == bytes)
      }
      for bytes in [Data([0xff]), Data(repeating: 0, count: 257)] {
        defaults.set(bytes, forKey: key)
        #expect(DividerPreferences.load(defaults) == DividerPreferences())
        #expect(defaults.data(forKey: key) == bytes)
      }
      defaults.set(text, forKey: key)
      #expect(DividerPreferences.load(defaults) == DividerPreferences())
      #expect(defaults.string(forKey: key) == text)
    }
  }

  @Test func invalidDelayDoesNotPartiallyOverwriteAValidChoice() throws {
    try isolated { defaults, _ in
      let original = DividerPreferences(blank: .ignore, hover: .quick, seconds: 10)
      original.save(defaults)
      for seconds in [Int.min, -1, 1, 4, 15, 31, Int.max] {
        DividerPreferences(blank: .hold, hover: .slow, seconds: seconds).save(defaults)
        #expect(DividerPreferences.load(defaults) == original)
      }
      DividerPreferences().save(defaults)
      #expect(DividerPreferences.load(defaults) == DividerPreferences())
    }
  }
}

@MainActor @Test func dividerLaunchOptInSurvivesQuitButNotRemoval() throws {
  let suite = "test.divider.launch." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let first = BarDivider(defaults: defaults)
  #expect(!first.collapseAtLaunch)
  first.collapseAtLaunch = true
  first.shutdown()
  let next = BarDivider(defaults: defaults)
  #expect(next.collapseAtLaunch)
  next.stop()
  #expect(!BarDivider(defaults: defaults).collapseAtLaunch)
}

@MainActor @Test func dividerRestoresActiveGroupingWithoutSeparateOptIn() throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let first = BarDivider(defaults: defaults)
  let group = BarRules(["arrOfNormalHidden": ["工具 >>> local.tool"]])
  #expect(!first.shouldRestoreGroups(group, owner: "local.owner"))
  first.applicationMode = true
  first.shutdown()
  let next = BarDivider(defaults: defaults)
  #expect(!next.collapseAtLaunch)
  #expect(next.shouldRestoreGroups(group, owner: "local.owner"))
  let hidden = BarRules(["arrOfForEverHidden": ["工具 >>> local.tool"]])
  #expect(next.shouldRestoreGroups(hidden, owner: "local.owner"))
  #expect(!next.shouldRestoreGroups(nil, owner: "local.owner"))
  let protected = BarRules(["arrOfNormalHidden": ["系统 >>> com.apple.test", "七巧 >>> local.owner"]])
  #expect(!next.shouldRestoreGroups(protected, owner: "local.owner"))
  next.applicationMode = false
  #expect(!BarDivider(defaults: defaults).shouldRestoreGroups(group, owner: "local.owner"))
}
