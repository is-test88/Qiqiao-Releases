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
  let pinned = barFrames(["owner", "a"])
  let visible = barFrames(["owner", "a", "music", "music"])
  #expect(samples.evaluate(pinned, pending: [3]) == .waiting)
  #expect(samples.evaluate(pinned, pending: [3]) == .waiting)
  #expect(samples.evaluate(visible, pending: []) == .waiting)
  #expect(samples.evaluate(visible, pending: []) == .stable)
  samples.reset()
  #expect(samples.evaluate(visible, pending: []) == .waiting)
  let reordered = barFrames(["music", "music", "owner", "a"])
  #expect(samples.evaluate(reordered, pending: []) == .waiting)
  #expect(samples.evaluate(reordered, pending: []) == .stable)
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

@Test func barPlacementTriggerMatrixAllowsOnlyExplicitEdits() {
  for compact in [false, true] {
    #expect(BarPlacementTrigger.explicitEdit.allowsPhysicalReorder(compact: compact))
    #expect(!BarPlacementTrigger.routineReveal.allowsPhysicalReorder(compact: compact))
    #expect(!BarPlacementTrigger.routineCollapse.allowsPhysicalReorder(compact: compact))
    #expect(!BarPlacementTrigger.visibilityRestore.allowsPhysicalReorder(compact: compact))
    #expect(!BarPlacementTrigger.showAllRecovery.allowsPhysicalReorder(compact: compact))
  }
}

@Test func barPlacementPreservesUnrankedAlwaysOrderWithoutSyntheticMoves() {
  // When the user only assigned hidden/collapsed apps without explicitly
  // reordering the always-visible row, keeping the existing visible relative
  // order avoids rewriting the user's system layout.
  let rules = BarRules([
    "arrOfNormalHidden": ["Music >>> music", "Mail >>> mail"],
    "arrOfForEverHidden": ["Secret >>> secret"],
  ])
  let visible = barFrames(["wechat", "owner", "raycast", "clash"])
  let desired = BarPlacement.ordered(visible, rules: rules, owner: "owner").map(\.bundle)
  #expect(desired == ["wechat", "owner", "raycast", "clash"])
  #expect(BarPlacement.step(visible, desired: desired) == nil)
}

@MainActor @Test func compactRoutineExpandAndCollapseNeverSchedulesPhysicalReorder() {
  let suite = UserDefaults(suiteName: "qiqiao.test.r4a.\(UUID().uuidString)")!
  let divider = BarDivider(defaults: suite)
  var alignCalls = 0
  divider.alignBoundary = { alignCalls += 1 }
  divider.applicationMode = true
  // Even if expand(automatic: true) is called repeatedly on macOS 27 compact mode,
  // it must not invoke physical boundary alignment or schedule arrangement drags.
  for _ in 0..<10 {
    divider.expand(automatic: true)
    #expect(!divider.arranging)
  }
  #expect(alignCalls == 0)
  suite.removePersistentDomain(forName: suite.volatileDomainNames.first ?? "")
}

@Test func barStripNeverExposesPrivateItemsDuringOverflowFallback() {
  let rules = BarRules([
    "arrOfAlwaysDisplay": ["WeChat >>> wechat"],
    "arrOfNormalHidden": ["Music >>> music", "Mail >>> mail"],
    "arrOfForEverHidden": ["Secret >>> secret"],
  ])
  let rows = [
    Target(pid: 10, name: "WeChat", detail: "", appOnly: false, bundle: "wechat"),
    Target(pid: 11, name: "Music", detail: "", appOnly: false, bundle: "music"),
    Target(pid: 12, name: "Mail", detail: "", appOnly: false, bundle: "mail"),
    Target(pid: 13, name: "Secret", detail: "", appOnly: false, bundle: "secret"),
  ]
  for collapsedOnly in [false, true] {
    let page = BarStripPage(rows: rows, rules: rules, section: .ordinary, page: 0, capacity: 8, collapsedOnly: collapsedOnly)
    #expect(!page.items.contains(where: { $0.bundle == "secret" }))
    #expect(!page.sections.contains(.privateItems))
  }
}

#if !QIQIAO_STORE
  @Test func barVisibilityCoalescesAppChangesDuringAnActiveRequest() throws {
    let active = try #require(BarVisibilityPlan(running: ["hidden"], hidden: ["hidden"], owner: "owner"))
    let first = try #require(BarVisibilityPlan(running: ["hidden", "browser"], hidden: ["hidden"], owner: "owner"))
    let latest = try #require(BarVisibilityPlan(
      running: ["hidden", "browser", "browser.helper"], hidden: ["hidden"], owner: "owner"))
    var updates = BarVisibilityUpdates()
    updates.enqueue(.init(plan: first, force: false, applied: {}, failed: {}), active: active)
    updates.enqueue(.init(plan: latest, force: false, applied: {}, failed: {}), active: active)
    #expect(updates.take()?.plan == latest)
    #expect(updates.take() == nil)

    updates.enqueue(.init(plan: first, force: false, applied: {}, failed: {}), active: active)
    updates.enqueue(.init(plan: active, force: false, applied: {}, failed: {}), active: active)
    #expect(updates.take() == nil)

    updates.enqueue(.init(plan: first, force: true, applied: {}, failed: {}), active: active)
    updates.enqueue(.init(plan: active, force: false, applied: {}, failed: {}), active: active)
    let pending = updates.take()
    let recovery = try #require(pending)
    #expect(recovery.force && recovery.plan == active)
  }

  @MainActor @Test func barVisibilityForceReappliesSamePlanAfterDisplayHotPlug() throws {
    let plan = try #require(BarVisibilityPlan(
      running: ["com.tencent.xinWeChat", "com.apple.finder", "io.github.is-test88.Qiqiao", "com.example.hidden"],
      hidden: ["com.example.hidden"],
      owner: "io.github.is-test88.Qiqiao",
      always: ["com.tencent.xinWeChat"]
    ))
    // Routine refresh with unchanged allowlist skips redundant activation
    #expect(!BarVisibility.shouldReapply(next: plan, current: plan, force: false))
    // Display hot-plug/unplug or wake MUST force-reapply even when running apps are unchanged
    #expect(BarVisibility.shouldReapply(next: plan, current: plan, force: true))
    #expect(BarVisibility.shouldReapply(next: plan, current: nil, force: false))
  }
#endif
