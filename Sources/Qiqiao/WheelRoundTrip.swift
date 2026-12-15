#if PREVIEW_FIXTURES
  import Foundation

  @MainActor enum WheelRoundTrip {
    static func run() throws {
      let args = CommandLine.arguments
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe",
        args.count == 4, let id = UUID(uuidString: args[2])
      else { throw CocoaError(.fileReadNoPermission) }
      let suite = "local.qiqiao.sandboxprobe.wheel." + id.uuidString
      guard let defaults = UserDefaults(suiteName: suite) else {
        throw CocoaError(.fileReadUnknown)
      }
      try MouseOpenStudy.run(defaults, stage: args[3])
      try MouseButtonStudy.run(defaults, stage: args[3])
      let wheel = Wheel()
      wheel.loadPreferences(defaults)
      let key = WheelPresetStore.key
      let bad = Data("future-version".utf8)
      let application = "local.qiqiao.example"
      var custom = WheelProfile(smoothY: true, feel: .gentle)
      custom.tuning.keys[.bypass] = .option
      func require(_ condition: Bool) throws {
        if !condition { throw CocoaError(.fileReadCorruptFile) }
      }
      try require(!wheel.enabled && wheel.trial.remaining == 0)
      switch args[3] {
      case "write":
        try require(defaults.object(forKey: key) == nil)
        wheel.replaceDevices([WheelDevice(connection: 77, vendor: 1, product: 2,
          transport: "USB", name: "fixture-private-device")])
        wheel.deviceProfiles["usb-0001-0002"] = custom
        wheel.vertical = false
        wheel.horizontal = true
        wheel.tuning.gain = 150
        wheel.rules.allowlist = true
        wheel.rules[application] = .custom(custom)
        wheel.rules["local.inherit"] = .inherit
        wheel.rules["local.system"] = .system
        wheel.ruleNames[application] = "fixture-private-label"
        try require(defaults.object(forKey: key) == nil)
        wheel.savePreferences()
        try require(wheel.savedPreset == wheel.currentPreset)
        guard let data = defaults.data(forKey: key) else { throw CocoaError(.fileWriteUnknown) }
        try require(!data.contains(Data("fixture-private-label".utf8)))
        try require(!data.contains(Data("fixture-private-device".utf8)))
        try require(String(decoding: data, as: UTF8.self).contains(#""version":2"#))
        wheel.tuning.gain = 50
        try require(wheel.changedPreset)
      case "read":
        try require(wheel.savedPreset != nil && !wheel.changedPreset && wheel.ruleNames.isEmpty)
        try require(wheel.deviceProfiles == ["usb-0001-0002": custom])
        try require(wheel.connectedDevices.isEmpty && wheel.lastWheelDevice == nil)
        try require(wheel.horizontal && !wheel.vertical && wheel.tuning.gain == 150)
        try require(wheel.rules.allowlist && wheel.rules.entries.count == 3)
        try require(wheel.rules[application] == .custom(custom))
        try require(
          wheel.rules.entries["local.inherit"] == .inherit && wheel.rules["local.system"] == .system
        )
        wheel.deviceProfiles.removeAll()
        wheel.rules.remove(application)
        wheel.restorePreferences()
        try require(!wheel.changedPreset)
        defaults.set(bad, forKey: key)
      case "damaged":
        try require(wheel.damagedPreset && wheel.savedPreset == nil)
        wheel.savePreferences()
        try require(defaults.data(forKey: key) == bad)
        wheel.resetPreferences()
        try require(!wheel.damagedPreset && !wheel.changedPreset)
      case "clean":
        try require(defaults.object(forKey: key) == nil && !wheel.damagedPreset)
        try require(wheel.deviceProfiles.isEmpty)
        try require(wheel.profile == WheelProfile(tuning: WheelTuning(keys: .mouseDefaults)) && wheel.rules == WheelRules())
        defaults.removePersistentDomain(forName: suite)
      default: throw CocoaError(.fileReadUnsupportedScheme)
      }
      try require(!wheel.enabled)
      print("wheel preset sandbox=1 stage=\(args[3]) tap=off")
    }
  }
#endif
