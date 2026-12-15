import Testing

@testable import Qiqiao

@Test func wheelRulesDistinguishUnidentifiedFromUnlistedApps() {
  let global = WheelProfile()
  var rules = WheelRules()
  rules[" \n"] = .system
  #expect(rules.entries.isEmpty)
  #expect(rules.resolve(nil, global: global) == global)
  #expect(rules["demo.Editor"] == .inherit)
  #expect(rules.entries.isEmpty)
  rules[" Demo.Editor\n"] = .system
  #expect(rules.entries == ["demo.editor": .system])
  #expect(rules.resolve("DEMO.editor", global: global) == nil)
  #expect(rules.resolve("demo.other", global: global) == global)
  #expect(rules.resolve(nil, global: global) == nil)
  #expect(rules.resolve(" \t", global: global) == nil)
  rules.remove("dEmO.editOr ")
  #expect(rules.resolve(nil, global: global) == global)
}

@Test func wheelRulesAllowlistOnlyIncludesExplicitProfiles() {
  let global = WheelProfile(smoothY: true)
  var rules = WheelRules()
  rules.allowlist = true
  #expect(rules.resolve("demo.app", global: global) == nil)
  #expect(rules.resolve(nil, global: global) == nil)
  #expect(!rules.hasActive(global: global))
  #expect(!rules.needsOutput(global: global))
  rules["demo.app"] = .system
  #expect(!rules.hasActive(global: global))
  rules["demo.APP"] = .inherit
  #expect(rules.entries == ["demo.app": .inherit])
  #expect(rules.resolve("demo.app", global: global) == global)
  #expect(rules.resolve("demo.other", global: global) == nil)
  #expect(rules.hasActive(global: global))
  #expect(rules.needsOutput(global: global))
  let changed = WheelProfile(vertical: false, horizontal: true)
  #expect(rules.resolve("demo.app", global: changed) == changed)
  #expect(!rules.needsOutput(global: changed))
  rules.remove("demo.app")
  #expect(!rules.hasActive(global: global))
}

@Test func wheelRulesAggregateOnlyReachableOutputAndKeepCustomValuesIndependent() {
  var global = WheelProfile(vertical: false)
  global.tuning.keys[.accelerate] = .option
  global.tuning.keys[.bypass] = .shift
  #expect(!global.active && !global.needsOutput)
  var rules = WheelRules()
  var custom = WheelProfile(vertical: false, horizontal: true, feel: .quick)
  custom.tuning.gain = 175
  rules["demo.app"] = .custom(custom)
  #expect(rules.hasActive(global: global))
  #expect(!rules.needsOutput(global: global))
  global.smoothX = true
  #expect(rules.resolve("demo.app", global: global) == custom)
  #expect(rules.needsOutput(global: global))
  rules.allowlist = true
  #expect(!rules.needsOutput(global: global))
  let snapshot = rules
  custom.horizontal = false
  custom.tuning.keys[.invert] = .command
  rules["demo.app"] = .custom(custom)
  #expect(custom.active && custom.needsOutput)
  #expect(rules.needsOutput(global: global))
  #expect(!snapshot.needsOutput(global: global))
  rules["demo.app"] = .system
  #expect(!rules.hasActive(global: global))
  #expect(!rules.needsOutput(global: global))
}
