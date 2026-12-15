import Foundation
import Testing

@testable import Qiqiao

private func withCycleRuleDefaults(_ test: (UserDefaults) throws -> Void) throws {
  let suite = "test.cycle.rules." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  try test(defaults)
}

private func ruleTarget(_ bundle: String, _ detail: String, app: Bool = false, titled: Bool = true)
  -> Target
{
  var target = Target(pid: 7, name: "示例", detail: detail, appOnly: app, bundle: bundle)
  target.hasWindowTitle = titled
  return target
}

@Test func cycleRulesPauseAndHideAreIndependent() throws {
  var rules = CycleRules()
  let pause = CycleRule(bundle: "com.example.App", name: "示例", pause: true)
  let exclude = CycleRule(bundle: "COM.example.app", name: "另一名称")
  let window = ruleTarget("com.example.app", "计划")
  try rules.add(pause)
  #expect(rules.pauses("com.example.app") && rules.allows(window))
  #expect(!rules.pauses(nil) && !rules.pauses("") && !rules.pauses("com.example.applet"))
  try rules.add(exclude)
  #expect(!rules.allows(window))
  #expect(!rules.allows(ruleTarget("com.example.app", "1 个可见窗口", app: true)))
  #expect(rules.allows(ruleTarget("com.example.other", "计划")))
  rules.remove(pause.id)
  #expect(!rules.pauses(window.bundle) && !rules.allows(window))
  rules.remove(exclude.id)
  #expect(rules.allows(window))
}

@Test func cycleRulesMatchOnlyRealWindowTitlesAndTreatPatternsLiterally() throws {
  var rules = CycleRules()
  try rules.add(CycleRule(bundle: "com.example.App", name: "示例", title: "a.*[B]"))
  #expect(!rules.allows(ruleTarget("com.example.app", "前缀 Ａ.*[ｂ] 后缀")))
  #expect(rules.allows(ruleTarget("com.example.app", "prefix abcB")))
  #expect(rules.allows(ruleTarget("com.example.other", "a.*[b]")))
  #expect(rules.allows(ruleTarget("", "a.*[b]")))
  try rules.add(CycleRule(bundle: "", name: "", title: "窗口"))
  #expect(!rules.allows(ruleTarget("", "窗口 1")))
  #expect(rules.allows(ruleTarget("com.example.app", "窗口 1", titled: false)))
  #expect(rules.allows(ruleTarget("com.example.app", "1 个可见窗口", app: true)))
  #expect(!rules.pauses("com.example.App"))
}

@Test func cycleRulesRejectInvalidScopesTextIDsAndDuplicateMeaning() throws {
  var rules = CycleRules()
  let first = CycleRule(bundle: "com.test", name: "示例", title: "ＡBC")
  try rules.add(first)
  let invalid: [CycleRule] = [
    .init(id: first.id, bundle: "other", name: "不同"),
    .init(bundle: "COM.Test", name: "不同", title: "abc"),
    .init(bundle: "", name: "全局"),
    .init(bundle: "", name: "全局", title: "abc", pause: true),
    .init(bundle: "com.test", name: "示例", title: "abc", pause: true),
    .init(bundle: "com.test", name: ""), .init(bundle: "com.test", name: "  "),
    .init(bundle: "com.test", name: "应\n用"),
    .init(bundle: "com.test", name: String(repeating: "名", count: 129)),
    .init(bundle: "", name: "", title: String(repeating: "字", count: 257)),
    .init(bundle: "", name: "", title: " abc"), .init(bundle: "", name: "", title: "abc　"),
    .init(bundle: "", name: "", title: "a\0b"), .init(bundle: "", name: "", title: "a\tb"),
    .init(bundle: "com..test", name: "应用"), .init(bundle: "bad id", name: "应用"),
    .init(bundle: String(repeating: "a", count: 256), name: "应用"),
  ]
  for rule in invalid {
    #expect(throws: (any Error).self) { try rules.add(rule) }
    #expect(rules.items == [first])
  }
}

@Test func cycleRulesRoundTripUpToCapacityWithoutLosingOrder() throws {
  try withCycleRuleDefaults { defaults in
    var rules = try CycleRules.load(defaults)
    #expect(rules.items.isEmpty)
    for i in 0..<64 {
      try rules.add(CycleRule(bundle: "com.test.\(i)", name: "应用 \(i)", title: "文稿 / \(i)"))
    }
    #expect(throws: (any Error).self) {
      try rules.add(CycleRule(bundle: "com.more", name: "更多"))
    }
    try rules.save(defaults)
    #expect(try CycleRules.load(defaults) == rules)
    rules.remove(rules.items[0].id)
    try rules.save(defaults)
    #expect(try CycleRules.load(defaults) == rules)
  }
}

@Test func cycleRulesPreserveDamagedOrFutureDocumentsUntilExplicitReset() throws {
  try withCycleRuleDefaults { defaults in
    let empty = CycleRules()
    let duplicate = CycleRule(bundle: "com.test", name: "示例")
    let rows = try JSONEncoder().encode([duplicate, duplicate])
    let invalid = [
      Data(), Data(count: 256 * 1024 + 1),
      Data(#"{"items":[],"version":2}"#.utf8),
      Data(#"{"items":[],"version":1,"version":1}"#.utf8),
      Data(#"{"extra":1,"items":[],"version":1}"#.utf8),
      Data("{\"items\":\(String(decoding: rows, as: UTF8.self)),\"version\":1}".utf8),
    ]
    for data in invalid {
      defaults.set(data, forKey: CycleRules.key)
      #expect(throws: (any Error).self) { try CycleRules.load(defaults) }
      #expect(throws: (any Error).self) { try empty.save(defaults) }
      #expect(defaults.data(forKey: CycleRules.key) == data)
    }
    defaults.set("unexpected", forKey: CycleRules.key)
    #expect(throws: (any Error).self) { try CycleRules.load(defaults) }
    #expect(throws: (any Error).self) { try empty.save(defaults) }
    #expect(defaults.string(forKey: CycleRules.key) == "unexpected")
    defaults.set(true, forKey: "unrelated")
    CycleRules.reset(defaults)
    #expect(defaults.object(forKey: CycleRules.key) == nil && defaults.bool(forKey: "unrelated"))
    #expect(try CycleRules.load(defaults) == empty)
  }
}
