import AppKit
import Testing
@testable import Qiqiao

private func chip(_ bundle: String) -> Target {
  Target(pid: 1, name: bundle, detail: "", appOnly: false, bundle: bundle)
}

@Test func barPlacementPersistsPreviouslyUnlistedIconsAndOwner() throws {
  let rows = ["a","b","owner","c"].map(chip)
  let rules = try BarRules().placing(rows[2], in: .always, before: "b", visible: rows)
  let loaded = try BarRules.decode(rules.encoded())
  #expect(loaded.sortedLive(rows).map(\.bundle) == ["a","owner","b","c"])
  let last = try loaded.placing(rows[0], in: .always, before: nil, visible: loaded.sortedLive(rows))
  #expect(last.always == ["owner","b","c","a"])
}

@Test func barPlacementCrossGroupKeepsAbsentAndLinkedRules() throws {
  let rules = BarRules(["arrOfForEverHidden":["Secret >>> absent"],
    "arrOfNormalHidden":["First >>> m", "Second >>> m","Last >>> n"]])
  let rows = ["m","n","a"].map(chip)
  let next = try rules.placing(rows[2], in: .ordinary, before: "n", visible: rows)
  #expect(next.sortedLive(rows).map(\.bundle) == ["m","a","n"])
  #expect(next.section("absent") == .privateItems)
  let values = try PropertyListSerialization.propertyList(from: next.encoded(), format: nil) as? [String:[String]]
  #expect(values?["arrOfNormalHidden"]?.prefix(2) == ["First >>> m", "Second >>> m"])
}

@Test func barPlacementPartitionsAroundBothLegacyDividersAndProtectsOwner() {
  let rules = BarRules(["arrOfForEverHidden":["Hidden >>> hide","Q >>> owner"],
    "arrOfNormalHidden":["Music >>> music"]])
  let input = ["music","a",BarPlacement.arrow,"hide","owner",BarPlacement.lock,"music"]
  let items = input.enumerated().map { i,id in BarPlacement(bundle:id, pid:Int32(i+1),
    frame:CGRect(x:i*30,y:0,width:26,height:24)) }
  let goal = BarPlacement.ordered(items, rules: rules, owner:"owner").map(\.bundle)
  #expect(goal == ["hide",BarPlacement.lock,"music","music",BarPlacement.arrow,"owner","a"])
  let step = BarPlacement.step(items, desired:goal)
  #expect(step?.source == 4)
  #expect(step?.move.neighbor == 1)
  #expect(BarPlacement.step(items, desired:input) == nil)
  #expect(BarPlacement.step(items, desired:[]) == nil)
}

@Test func barPlacementFiltersPhantomSystemFrames() {
  #expect(!BarSystemItem.validFrame(.zero))
  #expect(!BarSystemItem.validFrame(.infinite))
  #expect(!BarSystemItem.validFrame(CGRect(x:0,y:0,width:1920,height:30)))
  #expect(BarSystemItem.validFrame(CGRect(x:-340,y:0,width:22,height:30)))
}

@MainActor @Test func barPlacementOnlyRunsLatestEditAndCancelsPendingWork() async throws {
  let divider = BarDivider()
  var events = [Int]()
  divider.scheduleArrangement(delay: .milliseconds(25)) { events.append(1) }
  divider.scheduleArrangement(delay: .milliseconds(10)) { events.append(2) }
  #expect(divider.arranging)
  await divider.arrangementTask?.value
  #expect(events == [2])
  #expect(!divider.arranging)
  divider.scheduleArrangement(delay: .milliseconds(10)) { events.append(3) }
  divider.cancelArrangement()
  await divider.arrangementTask?.value
  #expect(events == [2])
  #expect(!divider.arranging)
}

@Test func barPlacementLegacyRejectsUnidentifiedIconsBeforeCollapse() {
  let frame = CGRect(x: 110, y: 0, width: 22, height: 24)
  let arrow = frame.offsetBy(dx: 50, dy: 0)
  let window: [String: Any] = [kCGWindowLayer as String: CGWindowLevelForKey(.statusWindow),
    kCGWindowOwnerPID as String: Int32(247), kCGWindowBounds as String: frame.dictionaryRepresentation]
  let icon = BarPlacement(bundle: "a", pid: 247, frame: frame)
  #expect(BarPlacement.verifiedLeftSide([icon], arrow: arrow, windows: [window]))
  #expect(!BarPlacement.verifiedLeftSide([], arrow: arrow, windows: [window]))
  let hosted = BarPlacement(bundle: "b", pid: 248, frame: frame)
  #expect(!BarPlacement.verifiedLeftSide([hosted], arrow: arrow, windows: [window]))
  #expect(BarPlacement.verifiedLeftSide([hosted], arrow: arrow, windows: [window],
    hostedOwner: { _, _ in 248 }))
  #expect(BarPlacement.verifiedLeftSide([], arrow: frame.offsetBy(dx: -50, dy: 0), windows: [window]))
}

@Test func barPlacementExpandsToLeftOfFirstOwnerAndPreservesOtherApps() throws {
  let rows = ["a", "b", "owner"].map(chip)
  let original = BarRules(["arrOfNormalHidden": ["Music >>> music", "Cloud >>> cloud"]])
  let pinned = try original.placing(rows[2], in: .always, before: "a", visible: rows)
  let reordered = try pinned.placing(rows[1], in: .always, before: "a", visible: pinned.sortedLive(rows))
  let ordinary = ["music", "cloud"].map(chip)
  let both = try reordered.placing(ordinary[1], in: .ordinary, before: "music", visible: ordinary)
  let rules = try BarRules.decode(both.encoded())
  #expect(rules.sortedLive(ordinary).map(\.bundle) == ["cloud", "music"])
  #expect(rules.always == ["owner", "b", "a"])
  for legacy in [false, true] {
    let input = ["a", "cloud", "owner", "music", "b"] + (legacy ? [BarPlacement.arrow] : [])
    let items = input.enumerated().map { i, id in BarPlacement(bundle: id, pid: Int32(i + 1),
      frame: CGRect(x: i * 32, y: 0, width: 30, height: 24)) }
    let expanded = BarPlacement.ordered(items, rules: rules, owner: "owner").map(\.bundle)
    #expect(expanded == ["cloud", "music"] + (legacy ? [BarPlacement.arrow] : []) + ["owner", "b", "a"])
    #expect(expanded.filter { $0 != BarPlacement.arrow && rules.section($0) == .always } == rules.always)
  }
}

@Test func barPlacementRestoresPinnedOrderWithoutRevealingOtherGroups() {
  let rules = BarRules(["arrOfAlwaysDisplay": ["Q >>> owner", "H >>> hr", "M >>> mos", "C >>> clean"],
    "arrOfNormalHidden": ["O >>> orb"], "arrOfForEverHidden": ["S >>> secret"]])
  let input = ["hr", "orb", "mos", "secret", "clean", "owner"]
  let visible = input.enumerated().compactMap { index, id -> BarPlacement? in
    guard BarPlacement.participates(id, rules: rules, mode: .collapsed, hidingPrivate: true) else { return nil }
    return BarPlacement(bundle: id, pid: Int32(index+1), frame: CGRect(x: index*30, y: 0, width: 25, height: 26))
  }
  #expect(visible.map(\.bundle) == ["hr", "mos", "clean", "owner"])
  let desired = BarPlacement.ordered(visible, rules: rules, owner: "owner").map(\.bundle)
  #expect(desired == ["owner", "hr", "mos", "clean"])
  let step = BarPlacement.step(visible, desired: desired)
  #expect(step?.source == 6 && step?.move.neighbor == 1)
  #expect(BarPlacement.participates("orb", rules: rules, mode: .expanded, hidingPrivate: true))
  #expect(!BarPlacement.participates("secret", rules: rules, mode: .expanded, hidingPrivate: true))
  #expect(BarPlacement.participates("secret", rules: rules, mode: .expanded, hidingPrivate: false))
}

private func barFrames(_ ids: [String]) -> [BarPlacement] {
  ids.enumerated().map { index, id in
    BarPlacement(bundle: id, pid: Int32(index + 1),
      frame: CGRect(x: index * 32, y: 3, width: 28, height: 24))
  }
}

@Test func barPlacementInterleavedGroupsConvergeAtOwnerForEveryStartingOrder() throws {
  // Exercise both unranked imports and a user who pinned another app to the left of Qiqiao.
  let ordinary = ["mail", "music"]
  let imported = BarRules(["arrOfNormalHidden": ["Mail >>> mail", "Music >>> music"]])
  let ranked = BarRules(["arrOfNormalHidden": ["Mail >>> mail", "Music >>> music"],
    "arrOfAlwaysDisplay": ["A >>> a", "Q >>> owner", "B >>> b"]])
  func permutations(_ ids: [String]) -> [[String]] {
    guard !ids.isEmpty else { return [[]] }
    return ids.flatMap { id in permutations(ids.filter { $0 != id }).map { [id] + $0 } }
  }
  for input in permutations(["a", "owner", "b", "music", "mail"]) {
    for rules in [imported, ranked] {
      var order = input
      var expected = rules.always.isEmpty ? input.filter { !ordinary.contains($0) } : rules.always
      expected.insert(contentsOf: ordinary, at: try #require(expected.firstIndex(of: "owner")))
      for _ in input.indices {
        let items = barFrames(order)
        let target = BarPlacement.ordered(items, rules: rules, owner: "owner").map(\.bundle)
        #expect(target == expected)
        if order == expected { break }
        let step = try #require(BarPlacement.step(items, desired: target))
        let source = Int(step.source) - 1
        let neighbor = Int(step.move.neighbor) - 1
        #expect(items[source].frame.contains(step.move.start))
        #expect(items[neighbor].frame.contains(step.move.end))
        let moved = order.remove(at: source)
        order.insert(moved, at: neighbor)
      }
      #expect(order == expected)
    }
  }
}

@Test func barPlacementWaitsForLateIconsAndRechecksChangedFrames() {
  var samples = BarPlacementSamples()
  func stable(_ icons: [BarPlacement], expecting: Set<pid_t>) -> Bool {
    samples.stable(icons, expecting: expecting)
  }
  let pinned = barFrames(["owner", "a"])
  let visible = barFrames(["owner", "a", "music", "music"])
  #expect(!stable(pinned, expecting: [3]))
  #expect(!stable(pinned, expecting: [3]))
  #expect(!stable(visible, expecting: [3]))
  #expect(stable(visible, expecting: [3]))
  samples.reset()
  #expect(!stable(visible, expecting: [3]))
  let reordered = barFrames(["music", "music", "owner", "a"])
  #expect(!stable(reordered, expecting: [1]))
  #expect(stable(reordered, expecting: [1]))
  var headless = BarPlacementSamples()
  #expect((0..<6).map { _ in headless.stable(pinned, expecting: [3]) } ==
    [false, false, false, false, false, true])
}

@Test func barPlacementMovesOneBlockingItemAndRejectsDifferentRows() throws {
  let input = barFrames(["owner", "music", "mail", "drive", "pin"])
  let goal = ["music", "mail", "drive", "owner", "pin"]
  let step = try #require(BarPlacement.step(input, desired: goal))
  #expect(step.source == 1 && step.move.neighbor == 4)
  #expect(step.move.end.x > input[3].frame.midX)
  var mismatched = input
  mismatched[3] = .init(bundle: "drive", pid: 4, frame: input[3].frame.offsetBy(dx: 0, dy: 60))
  #expect(BarPlacement.step(mismatched, desired: goal) == nil)
}

@Test func barGroupEditsApplyMembershipBeforeMouseIdleOrSorting() {
  #expect(CompactGroupEdit.action(mode: .off, grouped: true) == .startAndCollapse)
  #expect(CompactGroupEdit.action(mode: .expanded, grouped: true) == .collapse)
  #expect(CompactGroupEdit.action(mode: .collapsed, grouped: true) == .refresh)
  #expect(CompactGroupEdit.action(mode: .collapsed, grouped: false) == .release)
  #expect(CompactGroupEdit.action(mode: .expanded, grouped: false) == .release)
  #expect(CompactGroupEdit.action(mode: .off, grouped: false) == .none)
}
