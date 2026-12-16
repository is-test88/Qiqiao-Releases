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
  #expect(!original.hasPlacementOrder(owner: "owner"))
  #expect(try original.placing(ordinary[1], in: .ordinary, before: "music", visible: ordinary)
    .hasPlacementOrder(owner: "owner"))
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
