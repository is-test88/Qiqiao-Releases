import Foundation
import Testing

@testable import Qiqiao

private func target(_ bundle: String, pid: Int32 = 17, app: Bool = false) -> Target {
  Target(pid: pid, name: bundle, detail: "图标", appOnly: app, bundle: bundle)
}
@Test func partitionAndFallback() {
  let config: [String: Any] = [
    "arrOfNormalHidden": (1...9).map { "标题 >>> a" + String($0) },
    "arrOfForEverHidden": (1...22).map { "私有 >>> x" + String($0) },
    "arrOfAlwaysDisplay": (1...10).reversed().map { "标题 >>> a" + String($0) },
  ]
  let rules = BarRules(config)
  let running = (1...4).map { target("a" + String($0), app: true) }
  let rows = rules.merge(
    live: [target("a1"), target("a1"), target("a2"), target("other")], running: running)
  let normal = rows.filter { rules.section($0.bundle) == .ordinary }
  #expect(normal.count == 10)
  #expect(normal.filter { $0.pid > 0 && $0.appOnly }.count == 2)
  #expect(normal.filter { $0.pid == 0 }.count == 5)
  #expect(normal.first?.bundle == "a9")
  #expect(rows.filter { rules.section($0.bundle) == .privateItems }.count == 22)
  let others = rows.filter { rules.section($0.bundle) == .always }
  #expect(others.map(\.bundle) == ["a10", "other"])
  #expect(rules.section("other") == .always)
  #expect(others.first?.pid == 0)
  #expect(others.first?.appOnly == true)
}
@Test func hiddenWinsOverOrderAndMalformed() {
  let r = BarRules([
    "arrOfNormalHidden": ["bad", " >>> ", "a >>> b >>> ok", "more >>> ok", "same >>> private"],
    "arrOfForEverHidden": ["x >>> private"],
    "arrOfAlwaysDisplay": ["x >>> private", "x >>> inactive"],
  ])
  #expect(r.normal == ["ok"])
  #expect(r.section("private") == .privateItems)
  let rows = r.merge(live: [], running: [])
  #expect(rows.count == 3)
  let others = rows.filter { r.section($0.bundle) == .always }
  #expect(others.map(\.bundle) == ["inactive"])
  #expect(others.first?.pid == 0)
  #expect(others.first?.appOnly == true)
}

@Test func barRulesRoundTripKeepsOrderAndPrivateMembership() throws {
  let groups = [
    "arrOfNormalHidden": ["B >>> b", "C >>> c", "冲突 >>> PRIVATE"],
    "arrOfForEverHidden": ["保密 >>> private", "保密二 >>> private"],
    "arrOfAlwaysDisplay": ["A >>> a", "重名 >>> Private", "名 >>> 称 >>> offline"],
  ]
  var values: [String: Any] = groups
  values["unrelated"] = "不要导出"
  let data = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
  let rules = try BarRules.decode(data)
  let encoded = try rules.encoded()
  let dictionary =
    try PropertyListSerialization.propertyList(from: encoded, format: nil) as? [String: [String]]
  #expect(dictionary == groups)
  let restored = try BarRules.decode(encoded)
  #expect(restored == rules)
  let first = target("a")
  let second = target("a")
  let rows = restored.merge(
    live: [target("c"), target("z"), first, second, target("b"), target("x")], running: [])
  #expect(rows.map(\.bundle) == ["a", "a", "private", "offline", "b", "c", "z", "x"])
  #expect(rows.prefix(2).map(\.id) == [first.id, second.id])
  #expect(rows.first(where: { $0.bundle == "private" })?.name == "保密")
  #expect(restored.section("PrIvAtE") == .privateItems)
  #expect(restored.normal == ["b", "c"])
  #expect(rows.first(where: { $0.bundle == "offline" })?.name == "名 >>> 称")
}

@Test func barProfilesEditWithoutAffectingOtherLayouts() throws {
  var profiles = BarProfiles()
  let first = try BarRules().moving(bundle: "a", name: "甲", to: .always)
  let one = profiles.replaceSelected(with: first)
  let two = profiles.add(name: one.name, rules: first)
  #expect(one.name != two.name)
  let second = try first.moving(bundle: "b", name: "乙", to: .privateItems)
    .moving(bundle: "a", name: "忽略", to: .privateItems)
    .moving(bundle: "c", name: "丙", to: .ordinary)
  let ordered = try second.reordered(bundle: "b", by: -1)
  #expect(ordered.position(of: "b")?.index == 0)
  #expect(ordered.position(of: "a")?.count == 2)
  #expect(ordered.position(of: "c")?.index == 0)
  #expect(ordered.position(of: "d") == nil)
  let restored = try BarRules.decode(ordered.encoded())
  #expect(restored == ordered)
  #expect(restored.merge(live: [], running: []).map(\.bundle) == ["b", "c", "a"])
  let outOfBounds = try ordered.reordered(bundle: "b", by: .max)
  #expect(outOfBounds == ordered)
  let changed = try ordered.moving(bundle: "a", name: "甲", to: .always).removing(bundle: "b")
  #expect(changed.contains("a") && changed.section("a") == .always)
  #expect(!changed.contains("b"))
  let updated = profiles.replaceSelected(with: changed)
  #expect(updated.id == two.id && updated.name == two.name)
  let chosen = profiles.select(one.id)
  #expect(chosen?.rules == first)
  profiles.remove(two.id)
  #expect(profiles.selected == one)
  profiles.remove(one.id)
  #expect(profiles.selected == nil)
  #expect(first.removing(bundle: "a") == BarRules())
  profiles.add(name: "", rules: first)
  profiles.clear()
  #expect(profiles.profiles.isEmpty && profiles.selected == nil)
}

@Test func invalidBarEditsAndExportsThrow() {
  let invalid = BarRules(["arrOfAlwaysDisplay": ["坏 >>> ", "甲 >>> a"]])
  #expect(throws: (any Error).self) { try invalid.encoded() }
  #expect(throws: (any Error).self) { try BarRules().encoded() }
  #expect(throws: (any Error).self) {
    try BarRules().moving(bundle: "bad >>> x", name: "", to: .always)
  }
  let longName = String(repeating: "名", count: 1024)
  #expect(throws: (any Error).self) {
    try BarRules().moving(bundle: "x", name: longName, to: .always)
  }
}

@Test func barLargeValidXMLStillExportsWithinImportLimit() throws {
  let title = "组" + String(repeating: "x", count: 900)
  let groups = ["arrOfNormalHidden": (0..<610).map { title + " >>> app." + String($0) }]
  let input = try PropertyListSerialization.data(fromPropertyList: groups, format: .xml, options: 0)
  let rules = try BarRules.decode(input)
  let output = try rules.encoded()
  #expect(output.count <= BarRules.maxBytes)
  let restored = try BarRules.decode(output)
  #expect(restored == rules)
}

@Test func barAlwaysDisplaySurvivesCollectionAndCanReturnToDefault() throws {
  let saved = try BarRules().moving(bundle: "hr", name: "HR 助手", to: .always)
  let loaded = try BarRules.decode(saved.encoded())
  let result = try loaded.collecting([target("HR"), target("extra")])
  #expect(result.always == ["hr"])
  #expect(result.normal == ["extra"])
  let plan = try #require(BarVisibilityPlan(running: ["extra"], hidden: result.normal,
    owner: "owner", always: result.always))
  #expect(plan.allowed == ["hr", "owner"])
  let cleared = result.removing(bundle: "hr")
  #expect(!cleared.contains("hr") && cleared.section("hr") == .always)
}
