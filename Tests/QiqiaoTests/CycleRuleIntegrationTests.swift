import Foundation
import Testing

@testable import Qiqiao

@Test func cycleRulesFilterBeforeSearchAndPreserveActiveWindowAnchor() throws {
  let active = Target(pid: 10, name: "绘图", detail: "私密草稿", appOnly: false, bundle: "example.draw")
  let next = Target(pid: 10, name: "绘图", detail: "公开画板", appOnly: false, bundle: "example.draw")
  let last = Target(pid: 11, name: "阅读", detail: "读书笔记", appOnly: false, bundle: "example.reader")
  var rules = CycleRules()
  try rules.add(CycleRule(bundle: "", name: "", title: "私密"))
  for direction in [1, -1] {
    var list = CycleList()
    list.move(direction)
    list.freeze([active, next, last], order: [10, 11], active: 10, rules: rules)
    #expect(list.current?.id == (direction == 1 ? next.id : last.id))
    list.edit(.type("私密"))
    #expect(list.hasCandidates && list.current == nil)
    list.edit(.erase)
    list.edit(.erase)
    #expect(list.rows.map(\.id) == [next.id, last.id])
  }
  try rules.add(CycleRule(bundle: "example.draw", name: "绘图"))
  try rules.add(CycleRule(bundle: "example.reader", name: "阅读"))
  var empty = CycleList()
  empty.edit(.search)
  empty.freeze([active, next, last], order: [], rules: rules)
  #expect(!empty.loading && !empty.hasCandidates && empty.current == nil)
}

@MainActor @Test func cycleRulesStaleEditorCannotEraseNewerChoicesOrDamagedBytes() throws {
  let name = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let editor = CycleRuleSettings()
  editor.open(defaults)
  var other = CycleRules()
  try other.add(CycleRule(bundle: "example.notes", name: "笔记"))
  try other.save(defaults)
  #expect(throws: CocoaError.self) { try editor.commit(CycleRules(), defaults: defaults) }
  #expect(editor.value == other)
  #expect(try CycleRules.load(defaults) == other)
  let bytes = Data("invalid".utf8)
  defaults.set(bytes, forKey: CycleRules.key)
  #expect(throws: (any Error).self) { try editor.commit(CycleRules(), defaults: defaults) }
  #expect(editor.damaged && defaults.data(forKey: CycleRules.key) == bytes)
  editor.reset(defaults)
  #expect(!editor.damaged && editor.value.items.isEmpty)
  try editor.commit(other, defaults: defaults)
  editor.reset(defaults)
  #expect(try CycleRules.load(defaults) == other)
}
