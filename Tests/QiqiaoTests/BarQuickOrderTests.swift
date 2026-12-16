import Foundation
import Testing

@testable import Qiqiao

struct BarQuickOrderTests {
  private let sequence = ["a", "h", "x", "b", "i", "y", "c", "j", "z", "d"]

  private var rules: BarRules {
    BarRules([
      "arrOfNormalHidden": ["双图标 >>> a", "离线 >>> b", "三 >>> c", "四 >>> d", "重叠 >>> H"],
      "arrOfForEverHidden": ["私密一 >>> h", "私密二 >>> i", "私密三 >>> j"],
      "arrOfAlwaysDisplay": sequence.map { "排序 >>> " + $0 },
    ])
  }

  @Test func allDestinationsPreserveOtherSectionsAndOfflineSlots() throws {
    let original = rules
    let groups: [(BarSection, [Int])] = [
      (.ordinary, [0, 3, 6, 9]), (.privateItems, [1, 4, 7]), (.always, [2, 5, 8]),
    ]
    for (section, slots) in groups {
      for from in slots.indices {
        for to in slots.indices {
          let bundle = sequence[slots[from]]
          var group = slots.map { sequence[$0] }
          group.insert(group.remove(at: from), at: to)
          var expected = sequence
          for (slot, member) in zip(slots, group) { expected[slot] = member }

          let moved = try original.reordered(bundle: bundle.uppercased(), by: to - from)
          let restored = try BarRules.decode(moved.encoded())
          #expect(restored == moved)
          #expect(restored.normal == original.normal)
          #expect(restored.hidden == original.hidden)
          #expect(restored.section("H") == .privateItems)
          let rows = restored.merge(live: [], running: [])
          #expect(rows.map(\.bundle) == expected)
          #expect(rows.allSatisfy { $0.pid == 0 && $0.appOnly })
          #expect(rows.first { $0.bundle == "b" }?.name == "离线")
          for (index, id) in group.enumerated() {
            #expect(restored.section(id) == section)
            #expect(restored.position(of: id)?.index == index)
            #expect(restored.position(of: id)?.count == slots.count)
          }
          let reversed = try restored.reordered(bundle: bundle, by: from - to)
          #expect(reversed == original)
        }
      }
    }
  }

  @Test func linkedIconsMoveTogetherAndKeepTheirLiveOrder() throws {
    func icon(_ id: String, _ title: String) -> Target {
      Target(pid: 23, name: id, detail: title, appOnly: false, bundle: id)
    }
    let live = [
      icon("A", "第一枚"), icon("unranked", "未分组"), icon("c", "第三项"), icon("a", "第二枚"),
    ]
    let original = rules
    let position = try #require(original.position(of: "A"))
    #expect(position.count == 4)
    let last = try original.reordered(bundle: "a", by: position.count - 1 - position.index)
    #expect(last.sortedLive(live).map(\.detail) == ["第三项", "第一枚", "第二枚", "未分组"])
    let merged = last.merge(live: live, running: [])
    let ordinary = merged.filter { last.section($0.bundle) == .ordinary }
    #expect(ordinary.map(\.bundle) == ["b", "c", "d", "A", "a"])
    #expect(ordinary.first?.pid == 0)
    #expect(merged.last?.bundle == "unranked")
    let first = try last.reordered(bundle: "A", by: -3)
    #expect(first.sortedLive(live).map(\.detail) == ["第一枚", "第二枚", "第三项", "未分组"])
  }

  @Test func outOfRangeMovesAreNoOpsEvenAtIntegerLimits() throws {
    let original = rules
    for id in sequence {
      let position = try #require(original.position(of: id))
      for delta in [Int.min, -position.index - 1, 0, position.count - position.index, Int.max] {
        let result = try original.reordered(bundle: id, by: delta)
        #expect(result == original)
      }
    }
    let missing = try original.reordered(bundle: "unranked", by: -1)
    #expect(missing == original)
    let empty = try BarRules().reordered(bundle: "a", by: Int.max)
    #expect(empty == BarRules())
  }

  @Test func partialDisplayOrderRetainsBothImportedIconLabels() throws {
    let original = BarRules([
      "arrOfNormalHidden": ["甲 >>> a", "乙 >>> b", "丙 >>> c", "丁 >>> d"],
      "arrOfForEverHidden": ["私密 >>> h"],
      "arrOfAlwaysDisplay": ["第一枚 >>> a", "第二枚 >>> A", "其他 >>> x"],
    ])
    let last = try original.reordered(bundle: "a", by: 3)
    let data = try last.encoded()
    let decoded = try BarRules.decode(data)
    #expect(decoded == last)
    #expect(decoded.merge(live: [], running: []).map(\.bundle) == ["b", "x", "c", "d", "a", "h"])
    let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
    let entries = try #require(plist as? [String: [String]])
    #expect(
      entries["arrOfAlwaysDisplay"] == [
        "乙 >>> b", "其他 >>> x", "丙 >>> c", "丁 >>> d", "第一枚 >>> a", "第二枚 >>> A",
      ])
    #expect(entries["arrOfForEverHidden"] == ["私密 >>> h"])
  }
}

@Test func barOwnerIsAlwaysVisibleEvenInStaleRulesAndDuringCollection() throws {
  let owner = "io.github.is-test88.Qiqiao"
  let row = Target(pid: 1, name: "七巧", detail: "", appOnly: false, bundle: owner)
  let rules = BarRules(["arrOfAlwaysDisplay": ["A >>> a", "七巧 >>> " + owner]])
  for destination in [BarSection.ordinary, .privateItems] {
    #expect(try rules.moving(bundle: owner.uppercased(), name: "七巧", to: destination) == rules)
    #expect(try rules.placing(row, in: destination, before: nil, visible: []) == rules)
  }
  #expect(try BarRules().collecting([row]).normal.isEmpty)
  let old = BarRules(["arrOfForEverHidden": ["七巧 >>> " + owner.uppercased(), "B >>> b"],
                      "arrOfNormalHidden": ["七巧 >>> " + owner],
                      "arrOfAlwaysDisplay": ["A >>> a", "七巧 >>> " + owner]])
  let repaired = try BarRules.decode(old.encoded())
  #expect(repaired.always == ["a", owner])
  #expect(repaired.hidden == ["b"])
  #expect(repaired.normal.isEmpty)
  #expect(try repaired.reordered(bundle: owner, by: -1).always == [owner, "a"])
}
