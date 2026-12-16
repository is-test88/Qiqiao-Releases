import Foundation
import Testing

@testable import Qiqiao

@Test func cycleCombinesApplicationAndTitleWithinOneRealWindow() throws {
  let a = Target(pid: 1, name: "备忘录", detail: "项目复盘 2026", appOnly: false)
  let other = Target(pid: 2, name: "文稿", detail: a.detail, appOnly: false)
  let draft = Target(pid: 1, name: a.name, detail: "项目复盘 2026 草稿", appOnly: false)
  let budget = Target(pid: 1, name: a.name, detail: "差旅预算", appOnly: false)
  var rules = CycleRules()
  try rules.add(CycleRule(bundle: "", name: "", title: "草稿"))
  var list = CycleList()
  list.openSearch()
  list.replaceQuery("备忘录　复盘")
  list.freeze([other, draft, a, budget], order: [], rules: rules, grouped: true)
  #expect(list.current?.id == a.id)
  for q in ["复盘 备忘录", "BWL xmfp 2026", "　ＢＷＬ   ＸＭ  fupan "] {
    list.replaceQuery(q)
    #expect(list.rows.map(\.id) == [a.id])
  }
  list.replaceQuery("预算 复盘")
  #expect(list.current == nil)
  list.replaceQuery("　 ")
  #expect(list.current == nil)
  list.replaceQuery("")
  #expect(list.rows.map(\.id) == [other.id, a.id, budget.id])
}

@Test func cycleCombinedSearchKeepsSiblingSelectionAndNeverIndexesFallbackTitlePinyin() {
  let a = Target(pid: 1, name: "Notes", detail: "会议纪要", appOnly: false)
  let b = Target(pid: 1, name: a.name, detail: a.detail, appOnly: false)
  let app = Target(pid: 2, name: a.name, detail: a.detail, appOnly: true)
  let untitled = Target(pid: 3, name: a.name, detail: a.detail, appOnly: false, hasWindowTitle: false)
  var list = CycleList(capacity: 1)
  list.freeze([a, b, app, untitled], order: [], grouped: true)
  list.move(1)
  list.edit(.type("notes hy"))
  #expect(list.rows.map(\.id) == [a.id, b.id])
  #expect(list.current?.id == b.id)
  #expect(list.groupPosition(for: b.id)?.index == 2)
  list.edit(.clearQuery)
  #expect(list.current?.id == b.id && list.visible.first?.id == b.id)
}
