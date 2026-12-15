import Foundation
import Testing

@testable import Qiqiao

private final class CycleProfileDefaults: UserDefaults {
  var blocked: String?
  var preventRollback = false

  override func set(_ value: Any?, forKey key: String) {
    if key != blocked { super.set(value, forKey: key) }
  }

  override func removeObject(forKey key: String) {
    if !preventRollback { super.removeObject(forKey: key) }
  }
}

private func sampleCycleProfile() throws -> CycleProfile {
  var profile = CycleProfile()
  profile.appearance.style = .icon
  profile.appearance.size = .large
  profile.appearance.appsOnly = true
  profile.appearance.theme = .night
  profile.appearance.delay = .long
  profile.appearance.animated = false
  profile.order = .recent
  try profile.rules.add(CycleRule(bundle: "org.example.foo_App", name: "测试", pause: true))
  try profile.rules.add(CycleRule(bundle: "", name: "", title: "预算: A/B"))
  try profile.rules.add(CycleRule(bundle: "org.example.Editor", name: "编辑", title: "草稿"))
  return profile
}

@Test func cycleProfilePreservesPreferencesAndExceptionsWithoutWindowOrShortcutState() throws {
  let name = "test.cycle.profile." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  defaults.set(true, forKey: "windowCycle.v1")
  defaults.set("secret-session-title", forKey: "windowCycle.history")
  let original = try CycleProfile.read(defaults)
  #expect(original == CycleProfile())
  let profile = try sampleCycleProfile()
  let bytes = try profile.encoded()
  let text = String(decoding: bytes, as: UTF8.self)
  #expect(!text.contains("secret-session-title") && !text.contains("windowCycle.v1"))
  #expect(try CycleProfile.decode(bytes) == profile)
  try profile.apply(replacing: original, to: defaults)
  #expect(try CycleProfile.read(defaults).encoded() == bytes)
  #expect(defaults.bool(forKey: "windowCycle.v1"))
  #expect(defaults.string(forKey: "windowCycle.history") == "secret-session-title")
  defaults.set(false, forKey: "windowCycle.v1")
  try original.apply(replacing: profile, to: defaults)
  #expect(!defaults.bool(forKey: "windowCycle.v1"))
  #expect(try CycleProfile.read(defaults) == original)
}

@Test func cycleProfileRejectsUntrustedFieldsDuplicateKeysAndInvalidScope() throws {
  let profile = try sampleCycleProfile()
  let text = String(decoding: try profile.encoded(), as: UTF8.self)
  for (key, replacement) in [
    (#""version":1"#, #""version":2"#),
    (#""version":1"#, #""version":1,"version":1"#),
    (#""rules":"#, #""registered":true,"rules":"#),
    (#""pause":true"#, #""pause":true,"pause":true"#),
    (#""pause":true"#, #""pause":true,"pid":1"#),
    (#""org.example.foo_App""#, #""bad..app""#),
    (#""pause":false"#, #""pause":true"#),
    (#""night""#, #""unknown""#),
    (#""delay":400"#, #""delay":-1"#),
    (#""animated":false"#, #""animated":0"#),
    (#""recent""#, #""unsupported""#),
  ] {
    let bad = text.replacingOccurrences(of: key, with: replacement)
    try #require(bad != text)
    #expect(throws: (any Error).self) { try CycleProfile.decode(Data(bad.utf8)) }
  }
  #expect(throws: (any Error).self) {
    try CycleProfile.decode(Data(repeating: 32, count: CycleProfile.maxBytes + 1))
  }
}

@Test func cycleProfileProtectsNewerOrDamagedLocalPreferences() throws {
  let name = "test.cycle.conflict." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let profile = try sampleCycleProfile()
  let original = try CycleProfile.read(defaults)
  defaults.set(CycleOrder.name.rawValue, forKey: CycleOrder.key)
  #expect(throws: (any Error).self) { try profile.apply(replacing: original, to: defaults) }
  #expect(try CycleProfile.read(defaults).order == .name)
  for key in CycleAppearance.keys + [CycleOrder.key, CycleRules.key] {
    let corrupt = Data([0xff])
    defaults.set(corrupt, forKey: key)
    #expect(throws: (any Error).self) { try CycleProfile.read(defaults) }
    #expect(throws: (any Error).self) { try profile.apply(replacing: original, to: defaults) }
    #expect(defaults.data(forKey: key) == corrupt)
    defaults.removeObject(forKey: key)
  }
}

@Test func cycleProfileVerifiesWriteAndRollbackIncludingUnspecifiedKeys() throws {
  let name = "test.cycle.rollback." + UUID().uuidString
  let defaults = try #require(CycleProfileDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  defaults.set(CycleOrder.title.rawValue, forKey: CycleOrder.key)
  defaults.set("unrelated", forKey: "other")
  let original = try CycleProfile.read(defaults)
  var profile = try sampleCycleProfile()
  profile.appearance.windowScope = .excludeFullScreen
  profile.appearance.grouped = true
  profile.appearance.pointer = .acrossDisplays
  profile.appearance.desktopScope = .onScreen
  for key in CycleAppearance.keys + [CycleOrder.key, CycleRules.key] {
    defaults.blocked = key
    #expect(throws: (any Error).self) { try profile.apply(replacing: original, to: defaults) }
    #expect(try CycleProfile.read(defaults) == original)
    #expect(
      (CycleAppearance.keys + [CycleRules.key]).allSatisfy { defaults.object(forKey: $0) == nil })
    #expect(defaults.string(forKey: "other") == "unrelated")
  }
  defaults.preventRollback = true
  do {
    try profile.apply(replacing: original, to: defaults)
    Issue.record("未报告保存失败")
  } catch {
    #expect(error.localizedDescription.contains("无法确认"))
  }
}

@MainActor @Test func cycleProfileRollbackFailureRefreshesPartialRules() throws {
  let name = "test.cycle.partial." + UUID().uuidString
  let defaults = try #require(CycleProfileDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  var refreshed: CycleRules?
  let session = CycleProfileSession(defaults: defaults) {
    refreshed = try? CycleRules.load(defaults)
  }
  session.open()
  let next = try sampleCycleProfile()
  session.stage(next)
  defaults.blocked = "windowCycle.theme.v1"
  defaults.preventRollback = true
  session.confirm()
  #expect(session.error.contains("无法确认") && !session.undoAvailable)
  #expect(refreshed == next.rules && session.value.rules == next.rules)
  #expect(session.value.appearance.theme == .clay && session.pending == nil)
}

@Test func cycleProfileUsesLegacyBytesUntilWindowScopeChanges() throws {
  let name = "test.cycle.scope." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let legacy = Data(
    #"{"animated":true,"appsOnly":false,"delay":0,"order":"front","rules":[],"size":"regular","style":"detail","theme":"clay","version":1}"#.utf8)
  let baseline = try CycleProfile.decode(legacy)
  #expect(baseline == CycleProfile(appearance: CycleAppearance(theme: .clay)))
  baseline.appearance.save(defaults)
  #expect(try baseline.encoded() == legacy)
  for scope in WindowScope.allCases where scope != .all {
    var profile = try sampleCycleProfile()
    profile.appearance.windowScope = scope
    let bytes = try profile.encoded()
    let text = String(decoding: bytes, as: UTF8.self)
    #expect(text.contains(#""version":2"#))
    #expect(text.contains(#""windowScope":"\#(scope.rawValue)""#))
    let decoded = try CycleProfile.decode(bytes)
    #expect(decoded == profile)
    try decoded.apply(replacing: baseline, to: defaults)
    #expect(try CycleProfile.read(defaults) == profile)
    #expect(defaults.string(forKey: "windowCycle.windowScope.v1") == scope.rawValue)
    try baseline.apply(replacing: profile, to: defaults)
    #expect(try CycleProfile.read(defaults).encoded() == legacy)
  }
}

@Test func cycleProfileRequiresCanonicalVersionAndWindowScope() throws {
  var profile = CycleProfile()
  profile.appearance.windowScope = .regular
  let text = String(decoding: try profile.encoded(), as: UTF8.self)
  for (field, replacement) in [
    (#""version":2"#, #""version":1"#),
    (#""version":2"#, #""version":3"#),
    (#","windowScope":"regular""#, ""),
    (#""windowScope":"regular""#, #""windowScope":"regular","windowScope":"regular""#),
    (#""regular"}"#, #""all"}"#),
    (#""regular"}"#, #""future"}"#),
    (#""regular"}"#, #"null}"#),
    (#""regular"}"#, #"false}"#),
  ] {
    let bad = text.replacingOccurrences(of: field, with: replacement)
    try #require(bad != text)
    #expect(throws: (any Error).self) { try CycleProfile.decode(Data(bad.utf8)) }
  }
}

@Test func cycleGroupingKeepsLegacyBytesAndRoundTripsEveryScopeInBothModes() throws {
  let legacy = Data(
    #"{"animated":true,"appsOnly":false,"delay":0,"order":"front","rules":[],"size":"regular","style":"detail","theme":"clay","version":2,"windowScope":"regular"}"#.utf8)
  let decoded = try CycleProfile.decode(legacy)
  #expect(!decoded.appearance.grouped && decoded.appearance.windowScope == .regular)
  #expect(try decoded.encoded() == legacy)
  for scope in WindowScope.allCases {
    for appsOnly in [true, false] {
      var value = try sampleCycleProfile()
      value.appearance.windowScope = scope
      value.appearance.appsOnly = appsOnly
      let original = try value.encoded()
      value.appearance.grouped = true
      let bytes = try value.encoded()
      let text = String(decoding: bytes, as: UTF8.self)
      #expect(text.contains(#""grouped":true"#) && text.contains(#""version":3"#))
      #expect(try CycleProfile.decode(bytes) == value)
      value.appearance.grouped = false
      #expect(try value.encoded() == original)
    }
  }
}

@Test func cycleGroupingRejectsMissingDuplicateFalseOrWrongVersionFields() throws {
  var profile = CycleProfile()
  profile.appearance.grouped = true
  let text = String(decoding: try profile.encoded(), as: UTF8.self)
  for (key, replacement) in [
    (#""grouped":true,"#, ""),
    (#""grouped":true"#, #""grouped":true,"grouped":true"#),
    (#""grouped":true"#, #""grouped":false"#),
    (#""grouped":true"#, #""grouped":null"#),
    (#""grouped":true"#, #""grouped":1"#),
    (#""version":3"#, #""version":1"#),
    (#""version":3"#, #""version":2"#),
    (#""version":3"#, #""version":5"#),
    (#""version":3"#, #""version":3,"windowScope":"future""#),
  ] {
    let bad = text.replacingOccurrences(of: key, with: replacement)
    try #require(bad != text)
    #expect(throws: (any Error).self) { try CycleProfile.decode(Data(bad.utf8)) }
  }
}

@MainActor @Test func cycleGroupingSurvivesApplicationModeAndImportUndo() throws {
  let suite = "test.cycle.groups." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let session = CycleProfileSession(defaults: defaults, changed: {})
  session.open()
  var appearance = CycleAppearance(windowScope: .regular, grouped: true)
  session.select(appearance)
  appearance.appsOnly = true
  session.select(appearance)
  #expect(try CycleProfile.read(defaults).appearance == appearance)
  session.stage(CycleProfile())
  #expect(session.pending?.appearance.grouped == false && session.value.appearance.grouped)
  session.confirm()
  #expect(try CycleProfile.read(defaults) == CycleProfile())
  session.undo()
  #expect(try CycleProfile.read(defaults).appearance == appearance)
  appearance.appsOnly = false
  session.select(appearance)
  #expect(try CycleProfile.read(defaults).appearance == appearance)
}

@Test func cycleTimeOrdersRequireV4WithEveryScopeGroupingAndTargetMode() throws {
  for scope in WindowScope.allCases {
    for grouped in [false, true] {
      for appsOnly in [false, true] {
        var profile = try sampleCycleProfile()
        profile.appearance.windowScope = scope
        profile.appearance.grouped = grouped
        profile.appearance.appsOnly = appsOnly
        let original = try profile.encoded()
        let legacy = String(decoding: original, as: UTF8.self)
        let version = grouped ? 3 : (scope == .all ? 1 : 2)
        let promoted = legacy.replacingOccurrences(
          of: #""version":\#(version)"#, with: #""version":4"#)
        try #require(promoted != legacy)
        #expect(throws: CycleProfile.Failure.invalid) { try CycleProfile.decode(Data(promoted.utf8)) }
        for order in [CycleOrder.newest, .oldest] {
          profile.order = order
          let expected = promoted.replacingOccurrences(
            of: #""order":"recent""#, with: #""order":"\#(order.rawValue)""#)
          let bytes = try profile.encoded()
          #expect(bytes == Data(expected.utf8))
          #expect(try CycleProfile.decode(bytes) == profile)
          for previous in 1...3 {
            let wrong = expected.replacingOccurrences(
              of: #""version":4"#, with: #""version":\#(previous)"#)
            #expect(throws: CycleProfile.Failure.invalid) { try CycleProfile.decode(Data(wrong.utf8)) }
          }
        }
        profile.order = .recent
        #expect(try profile.encoded() == original)
      }
    }
  }
}

@Test func cycleTimeOrderKeepsCanonicalV3BytesAndRejectsFutureVersion() throws {
  let legacy = #"{"animated":true,"appsOnly":false,"delay":0,"grouped":true,"order":"title","rules":[],"size":"regular","style":"detail","theme":"clay","version":3,"windowScope":"regular"}"#
  var profile = try CycleProfile.decode(Data(legacy.utf8))
  #expect(try profile.encoded() == Data(legacy.utf8))
  profile.order = .oldest
  let text = String(decoding: try profile.encoded(), as: UTF8.self)
  let future = text.replacingOccurrences(of: #""version":4"#, with: #""version":7"#)
  #expect(throws: CycleProfile.Failure.newer) { try CycleProfile.decode(Data(future.utf8)) }
  profile.order = .title
  #expect(try profile.encoded() == Data(legacy.utf8))
}

@Test func cyclePointerUsesV5OnlyWhenEnabledAndOldImportsTurnItOff() throws {
  let suite = "test.cycle.pointer." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  var current = try CycleProfile.read(defaults)
  for version in 1...4 {
    var legacy = CycleProfile()
    if version >= 2 { legacy.appearance.windowScope = .regular }
    if version >= 3 { legacy.appearance.grouped = true }
    if version == 4 { legacy.order = .newest }
    let original = try legacy.encoded()
    let text = String(decoding: original, as: UTF8.self)
    try #require(text.contains(#""version":\#(version)"#) && !text.contains("pointer"))
    let decoded = try CycleProfile.decode(original)
    #expect(decoded.appearance.pointer == .off)
    for mode in [CyclePointerMode.acrossDisplays, .always] {
      var profile = legacy
      profile.appearance.pointer = mode
      let bytes = try profile.encoded()
      let expected = text
        .replacingOccurrences(of: #""version":\#(version)"#, with: #""version":5"#)
        .replacingOccurrences(of: #""rules":"#, with: #""pointer":"\#(mode.rawValue)","rules":"#)
      #expect(bytes == Data(expected.utf8))
      let imported = try CycleProfile.decode(bytes)
      #expect(imported == profile)
      try imported.apply(replacing: current, to: defaults)
      #expect(defaults.string(forKey: "windowCycle.pointer.v1") == mode.rawValue)
      #expect(try CycleProfile.read(defaults) == profile)
      try decoded.apply(replacing: imported, to: defaults)
      current = try CycleProfile.read(defaults)
      #expect(current.appearance.pointer == .off)
      #expect(try current.encoded() == original)
    }
  }
}

@Test func cyclePointerRejectsMissingDuplicateInvalidOrDowngradedModes() throws {
  var profile = CycleProfile()
  profile.appearance.pointer = .always
  let text = String(decoding: try profile.encoded(), as: UTF8.self)
  for replacement in [
    "", #""pointer":null,"#, #""pointer":true,"#, #""pointer":"off","#,
    #""pointer":"unknown","#, #""pointer":"always","pointer":"always","#,
  ] {
    let bad = text.replacingOccurrences(of: #""pointer":"always","#, with: replacement)
    try #require(bad != text)
    #expect(throws: CycleProfile.Failure.invalid) { try CycleProfile.decode(Data(bad.utf8)) }
  }
  for version in 1...4 {
    let bad = text.replacingOccurrences(of: #""version":5"#, with: #""version":\#(version)"#)
    #expect(throws: CycleProfile.Failure.invalid) { try CycleProfile.decode(Data(bad.utf8)) }
  }
}

@Test func cyclePointerRollbackRestoresPreviousModeAndRejectsStaleConfirmation() throws {
  let suite = "test.cycle.pointer.rollback." + UUID().uuidString
  let defaults = try #require(CycleProfileDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  var previous = CycleProfile()
  previous.appearance.pointer = .acrossDisplays
  previous.appearance.save(defaults)
  var next = try sampleCycleProfile()
  next.appearance.pointer = .always
  defaults.blocked = CycleRules.key
  #expect(throws: CycleProfile.Failure.write) { try next.apply(replacing: previous, to: defaults) }
  #expect(try CycleProfile.read(defaults) == previous)
  defaults.blocked = nil
  defaults.set("off", forKey: "windowCycle.pointer.v1")
  #expect(throws: CycleProfile.Failure.changed) { try next.apply(replacing: previous, to: defaults) }
  #expect(try CycleProfile.read(defaults) == CycleProfile())
}

@Test func cycleDesktopScopeUsesV6ForBothModesAndLegacyImportsResetIt() throws {
  let suite = "test.cycle.desktop." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  var current = try CycleProfile.read(defaults)
  for appsOnly in [false, true] {
    for version in 1...5 {
      var legacy = CycleProfile()
      legacy.appearance.appsOnly = appsOnly
      if version >= 2 { legacy.appearance.windowScope = .regular }
      if version >= 3 { legacy.appearance.grouped = true }
      if version >= 4 { legacy.order = .newest }
      if version == 5 { legacy.appearance.pointer = .always }
      let original = try legacy.encoded()
      let text = String(decoding: original, as: UTF8.self)
      try #require(text.contains(#""version":\#(version)"#) && !text.contains("desktopScope"))
      let decoded = try CycleProfile.decode(original)
      #expect(decoded.appearance.desktopScope == .all)
      for scope in [DesktopScope.onScreen, .offScreen, .unknown] {
        var profile = legacy
        profile.appearance.desktopScope = scope
        let expected = text
          .replacingOccurrences(of: #""version":\#(version)"#, with: #""version":6"#)
          .replacingOccurrences(of: #""delay":0,"#, with: #""delay":0,"desktopScope":"\#(scope.rawValue)","#)
        let bytes = try profile.encoded()
        #expect(bytes == Data(expected.utf8))
        let imported = try CycleProfile.decode(bytes)
        #expect(imported == profile)
        try imported.apply(replacing: current, to: defaults)
        #expect(defaults.string(forKey: "windowCycle.desktopScope.v1") == scope.rawValue)
        #expect(try CycleProfile.read(defaults) == profile)
        try decoded.apply(replacing: imported, to: defaults)
        current = try CycleProfile.read(defaults)
        #expect(current.appearance.desktopScope == .all)
        #expect(try current.encoded() == original)
      }
    }
  }
}

@Test func cycleDesktopScopeRejectsInvalidVersionAndAmbiguousFields() throws {
  var profile = CycleProfile()
  profile.appearance.desktopScope = .onScreen
  let text = String(decoding: try profile.encoded(), as: UTF8.self)
  for replacement in [
    "", #""desktopScope":null,"#, #""desktopScope":0,"#, #""desktopScope":"all","#,
    #""desktopScope":"future","#, #""desktopScope":"onScreen","desktopScope":"onScreen","#,
  ] {
    let bad = text.replacingOccurrences(of: #""desktopScope":"onScreen","#, with: replacement)
    try #require(bad != text)
    #expect(throws: CycleProfile.Failure.invalid) { try CycleProfile.decode(Data(bad.utf8)) }
  }
  for version in 1...5 {
    let bad = text.replacingOccurrences(of: #""version":6"#, with: #""version":\#(version)"#)
    #expect(throws: CycleProfile.Failure.invalid) { try CycleProfile.decode(Data(bad.utf8)) }
  }
}

@Test func cycleDesktopScopeRestoresPreviousValueAndBlocksStaleConfirmation() throws {
  let suite = "test.cycle.desktop.rollback." + UUID().uuidString
  let defaults = try #require(CycleProfileDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  var original = CycleProfile()
  original.appearance.desktopScope = .offScreen
  original.appearance.save(defaults)
  var next = try sampleCycleProfile()
  next.appearance.desktopScope = .unknown
  defaults.blocked = CycleRules.key
  #expect(throws: CycleProfile.Failure.write) { try next.apply(replacing: original, to: defaults) }
  #expect(try CycleProfile.read(defaults) == original)
  defaults.blocked = nil
  defaults.set("onScreen", forKey: "windowCycle.desktopScope.v1")
  #expect(throws: CycleProfile.Failure.changed) { try next.apply(replacing: original, to: defaults) }
  #expect(try CycleProfile.read(defaults).appearance.desktopScope == .onScreen)
}
