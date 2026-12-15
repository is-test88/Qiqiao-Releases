import Foundation
import Testing

@testable import Qiqiao

@Test func barRowMoveRequiresSameRevisionVisibleRowsAndSameGroup() throws {
  let rules = BarRules([
    "arrOfNormalHidden": ["A >>> a", "B >>> b", "C >>> c"],
    "arrOfForEverHidden": ["D >>> d"],
    "arrOfAlwaysDisplay": ["A >>> a", "D >>> d", "B >>> b", "C >>> c"]
  ])
  let revision = UUID()
  let rows = ["a", "a", "b", "c", "d", "e"].map {
    Target(pid: 5, name: "same", detail: "", appOnly: true, bundle: $0)
  }
  let move = BarRowMove(row: rows[0].id, revision: revision)
  let copy = try JSONDecoder().decode(BarRowMove.self, from: JSONEncoder().encode(move))
  func drop(_ index: Int, current: UUID? = nil, visible: [Target]? = nil) throws -> BarRules? {
    try copy.reordered(onto: rows[index].id, revision: current ?? revision,
      visible: visible ?? rows, rules: rules, section: .ordinary)
  }
  for invalid in [0, 1, 4, 5] { #expect(try drop(invalid) == nil) }
  #expect(try drop(3, current: UUID()) == nil)
  #expect(try drop(3, visible: Array(rows.dropFirst())) == nil)
  #expect(try drop(3, visible: Array(rows.prefix(3))) == nil)
  let result = try #require(try drop(3))
  #expect(result.position(of: "a")?.index == 2)
  #expect(result.position(of: "b")?.index == 0)
  #expect(result.position(of: "c")?.index == 1)
  #expect(result.section("d") == .privateItems)
}

@Test func barRowMoveUndoRestoresOrderAndInvalidatesEarlierDrag() throws {
  let rules = BarRules(["arrOfAlwaysDisplay": ["A >>> a", "B >>> b"]])
  var library = BarLibrary()
  library.change { _ = $0.replaceSelected(with: rules) }
  let rows = ["a", "b"].map {
    Target(pid: 1, name: $0, detail: "", appOnly: true, bundle: $0)
  }
  let move = BarRowMove(row: rows[1].id, revision: library.revision)
  let updated = try #require(try move.reordered(onto: rows[0].id, revision: library.revision,
    visible: rows, rules: rules, section: .always))
  library.change { _ = $0.replaceSelected(with: updated) }
  #expect(library.layouts.selected?.rules.position(of: "b")?.index == 0)
  library.undo()
  #expect(library.layouts.selected?.rules == rules)
  #expect(try move.reordered(onto: rows[0].id, revision: library.revision, visible: rows,
    rules: rules, section: .always) == nil)
}
