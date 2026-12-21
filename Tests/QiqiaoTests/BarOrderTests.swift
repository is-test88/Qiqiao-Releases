import AppKit
import Testing

@testable import Qiqiao

private func icon(_ id: String, x: CGFloat) -> BarPlacement {
  BarPlacement(bundle: id, pid: Int32(x) + 1, frame: CGRect(x: x, y: 3, width: 28, height: 24))
}

private func row(_ ids: [String]) -> [BarPlacement] {
  ids.enumerated().map { icon($1, x: CGFloat($0) * 32) }
}

private let groups = BarRules([
  "arrOfAlwaysDisplay": ["钉 >>> pin"],
  "arrOfNormalHidden": ["云 >>> cloud", "邮 >>> mail", "音 >>> music"],
  "arrOfForEverHidden": ["密 >>> secret"],
])

@Test func barSavedOrderNeedsTheCollapsedGroupTogetherInOrderNextToQiqiao() {
  #expect(BarPlacement.matchesSavedOrder(row(["pin", "cloud", "mail", "music", "owner"]), rules: groups, owner: "owner") == true)
  // Reported: the icons reappear wherever they were before they were grouped.
  #expect(BarPlacement.matchesSavedOrder(row(["cloud", "pin", "owner", "music", "mail"]), rules: groups, owner: "owner") == false)
  // Right place, wrong order inside the group.
  #expect(BarPlacement.matchesSavedOrder(row(["pin", "mail", "cloud", "music", "owner"]), rules: groups, owner: "owner") == false)
  // An always-visible icon inside the block breaks it.
  #expect(BarPlacement.matchesSavedOrder(row(["cloud", "pin", "mail", "music", "owner"]), rules: groups, owner: "owner") == false)
  // Ungrouped icons keep their own places on both sides.
  #expect(BarPlacement.matchesSavedOrder(row(["wechat", "cloud", "mail", "music", "owner", "clash"]), rules: groups, owner: "owner") == true)
}

@Test func barSavedOrderIgnoresIconsTheArrangementNeverMoves() {
  // The hidden group is shown by "show all" and is never ordered by moving it.
  let shown = ["pin", "secret", "cloud", "secret", "mail", "music", "owner"]
  #expect(BarPlacement.matchesSavedOrder(row(shown), rules: groups, owner: "owner") == true)
  // Applications that are not running simply do not take part.
  let partial = ["pin", "mail", "music", "owner"]
  #expect(BarPlacement.matchesSavedOrder(row(partial), rules: groups, owner: "owner") == true)
  let late = ["music", "pin", "mail", "owner"]
  #expect(BarPlacement.matchesSavedOrder(row(late), rules: groups, owner: "owner") == false)
}

@Test func barSavedOrderIsNotJudgedWithoutQiqiaoOnThatDisplay() {
  #expect(BarPlacement.matchesSavedOrder(row(["pin", "cloud", "mail", "owner"]), rules: groups, owner: "owner") == true)
  #expect(BarPlacement.matchesSavedOrder(row(["pin", "cloud", "mail"]), rules: groups, owner: "owner") == nil)
}

@Test func barOrderRepairWaitsForTheNextCollapseAndIsBounded() {
  var repair = BarOrderRepair()
  // The expectation macro evaluates its expression on an immutable copy.
  func take() -> Bool { repair.take() }
  #expect(!take())
  // A routine reveal only looks. The move happens after the icons are hidden again.
  repair.revealed(ordered: false)
  #expect(repair.needed)
  #expect(take())
  #expect(!repair.needed)
  #expect(!take())
  repair.revealed(ordered: false)
  #expect(take())
  repair.revealed(ordered: false)
  // Two repairs that did not help must not keep showing and hiding the group.
  #expect(!take())
  // A user edit deserves fresh attempts.
  repair.edited()
  repair.revealed(ordered: false)
  #expect(take())
  // A reveal that is already in order forgets earlier failures.
  repair.revealed(ordered: true)
  for _ in 0..<2 {
    repair.revealed(ordered: false)
    #expect(take())
  }
  repair.revealed(ordered: false)
  #expect(!take())
}

@Test func barOrderRepairMovesIconsSilentlyAndStillOwnsTheCollapsedGroups() {
  for compact in [false, true] {
    #expect(BarPlacementTrigger.orderRepair.allowsPhysicalReorder(compact: compact))
    #expect(BarPlacementTrigger.explicitEdit.allowsPhysicalReorder(compact: compact))
    #expect(!BarPlacementTrigger.routineReveal.allowsPhysicalReorder(compact: compact))
  }
  #expect(BarPlacementTrigger.orderRepair.returnsToGroups && !BarPlacementTrigger.orderRepair.informsUser)
  #expect(BarPlacementTrigger.explicitEdit.returnsToGroups && BarPlacementTrigger.explicitEdit.informsUser)
  #expect(!BarPlacementTrigger.routineReveal.returnsToGroups)
}

@MainActor private func compactBarForEditing() throws -> (BarDivider, NSStatusItem, UserDefaults) {
  _ = NSApplication.shared
  let name = "qiqiao.test.order." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  let divider = BarDivider(defaults: defaults)
  let anchor = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  divider.anchor = anchor
  divider.anchorBound = { true }
  divider.ownerIdentifier = { "local.qiqiao.test" }
  divider.pointerHeld = { false }
  divider.displayReady = { _ in true }
  divider.visibilityRules = {
    BarRules(["arrOfNormalHidden": ["离线 >>> offline.demo"], "arrOfForEverHidden": ["保密 >>> secret.demo"]])
  }
  return (divider, anchor, defaults)
}

@MainActor private func release(_ bar: (BarDivider, NSStatusItem, UserDefaults)) {
  bar.0.shutdown()
  NSStatusBar.system.removeStatusItem(bar.1)
  bar.2.removePersistentDomain(forName: bar.2.volatileDomainNames.first ?? "")
}

@MainActor @Test func compactEditShowsTheCollapsedGroupWhileArrangingAndHidesItAfterwards() throws {
  let bar = try compactBarForEditing()
  defer { release(bar) }
  let divider = bar.0
  #expect(divider.applyCompactGroups(grouped: true, reveal: true))
  // Collapsed icons can only be moved while they are on screen. The hidden
  // group is not part of an edit and stays hidden the whole time.
  #expect(divider.mode == .expanded && divider.revealedForArrangement && divider.hidingPrivate)
  divider.collapseAfterArrangement()
  #expect(divider.mode == .collapsed && !divider.revealedForArrangement && divider.hidingPrivate)
}

@MainActor @Test func compactArrangementNeverLeavesTheGroupShown() throws {
  let bar = try compactBarForEditing()
  defer { release(bar) }
  let divider = bar.0
  #expect(divider.applyCompactGroups(grouped: true, reveal: true))
  // An arrangement that is cut short by sleep returns to the groups at once.
  divider.desktopSuspended(Notification(name: NSWorkspace.willSleepNotification))
  #expect(divider.mode == .collapsed && !divider.revealedForArrangement)
  #expect(divider.applyCompactGroups(grouped: true, reveal: true))
  // A request to stay open, from the user or the system, ends the arrangement.
  divider.keepOpen("已显示全部图标")
  #expect(divider.mode == .expanded && !divider.revealedForArrangement)
  #expect(!divider.willAutoCollapse)
}

@MainActor @Test func compactEditsWithoutPermissionOrMovableIconsStillCollapseAtOnce() throws {
  let bar = try compactBarForEditing()
  defer { release(bar) }
  let divider = bar.0
  #expect(divider.applyCompactGroups(grouped: true))
  #expect(divider.mode == .collapsed && !divider.revealedForArrangement)
  // The arrangement of a collapsed bar cannot schedule its own auto-collapse.
  #expect(!divider.willAutoCollapse)
}

@MainActor @Test func compactStagedArrangementDoesNotArmTheAutoCollapseTimer() throws {
  let bar = try compactBarForEditing()
  defer { release(bar) }
  let divider = bar.0
  divider.seconds = 3
  #expect(divider.applyCompactGroups(grouped: true, reveal: true))
  #expect(divider.mode == .expanded && !divider.willAutoCollapse)
}

@MainActor private func collapsedBarWithReader(
  _ icons: @escaping @MainActor () -> [BarPlacement]?
) throws -> (BarDivider, NSStatusItem, UserDefaults, reads: () -> Int, repairs: () -> Int) {
  let bar = try compactBarForEditing()
  bar.0.visibilityRules = { groups }
  bar.0.applicationMode = true
  bar.0.start()
  bar.0.collapseIfExpanded()
  var reads = 0
  var repairs = 0
  // The scan is replaced: the test never reads or moves a real icon. Its rows
  // name this build's own icon the way the divider does.
  func own(_ ids: [String]) -> [BarPlacement] { row(ids.map { $0 == "owner" ? "local.qiqiao.test" : $0 }) }
  bar.0.revealedPlacements = { _, _, _ in
    reads += 1
    return icons().map { own($0.map(\.bundle)) }
  }
  bar.0.repairOrder = { repairs += 1 }
  return (bar.0, bar.1, bar.2, { reads }, { repairs })
}

@MainActor @Test func compactRoutineRevealOnlyLooksAndRepairsAfterTheNextCollapse() async throws {
  let bar = try collapsedBarWithReader { row(["cloud", "pin", "owner", "music", "mail"]) }
  defer { release((bar.0, bar.1, bar.2)) }
  let divider = bar.0
  divider.expand()
  #expect(divider.mode == .expanded && !divider.revealedForArrangement)
  // Nothing is read or moved while the pointer may be heading for an icon.
  try await Task.sleep(for: .milliseconds(200))
  #expect(bar.reads() == 0 && bar.repairs() == 0)
  try await Task.sleep(for: .milliseconds(600))
  #expect(bar.reads() == 1 && bar.repairs() == 0)
  // The group is hidden again; only now is the order put back.
  divider.collapseIfExpanded()
  #expect(divider.mode == .collapsed && bar.repairs() == 0)
  try await Task.sleep(for: .milliseconds(1700))
  #expect(bar.repairs() == 1)
}

@MainActor @Test func compactRevealThatIsAlreadyInOrderNeverSchedulesARepair() async throws {
  let bar = try collapsedBarWithReader { row(["pin", "cloud", "mail", "music", "owner"]) }
  defer { release((bar.0, bar.1, bar.2)) }
  bar.0.expand()
  try await Task.sleep(for: .milliseconds(800))
  #expect(bar.reads() == 1)
  bar.0.collapseIfExpanded()
  try await Task.sleep(for: .milliseconds(1700))
  #expect(bar.repairs() == 0)
}

@MainActor @Test func compactEditArrangementIsNotMistakenForARoutineReveal() async throws {
  let bar = try collapsedBarWithReader { row(["cloud", "pin", "owner", "music", "mail"]) }
  defer { release((bar.0, bar.1, bar.2)) }
  #expect(bar.0.applyCompactGroups(grouped: true, reveal: true))
  try await Task.sleep(for: .milliseconds(800))
  // The edit itself owns the order; no second request follows.
  #expect(bar.reads() == 0 && bar.repairs() == 0)
}

@MainActor @Test func compactArrangementReturnsToTheGroupsHoweverItEnds() async throws {
  let bar = try compactBarForEditing()
  defer { release(bar) }
  let divider = bar.0
  // Ends before it moves anything, for example because the pointer never became idle.
  #expect(divider.applyCompactGroups(grouped: true, reveal: true))
  divider.scheduleArrangement(delay: .milliseconds(10)) {}
  await divider.arrangementTask?.value
  #expect(divider.mode == .collapsed && !divider.revealedForArrangement)
  // Cancelled before it starts, for example by leaving the space.
  #expect(divider.applyCompactGroups(grouped: true, reveal: true))
  divider.scheduleArrangement(delay: .seconds(5)) {}
  divider.cancelArrangement()
  try await Task.sleep(for: .milliseconds(120))
  #expect(divider.mode == .collapsed && !divider.revealedForArrangement && !divider.arranging)
}

@MainActor @Test func compactArrangementHandsTheGroupToTheOneThatReplacesIt() async throws {
  let bar = try compactBarForEditing()
  defer { release(bar) }
  let divider = bar.0
  #expect(divider.applyCompactGroups(grouped: true, reveal: true))
  divider.scheduleArrangement(delay: .milliseconds(10)) {}
  var handedOver = false
  divider.scheduleArrangement(delay: .milliseconds(80)) {
    // The edit that replaces the first one finds the group shown and continues.
    handedOver = divider.revealedForArrangement && divider.mode == .expanded
  }
  await divider.arrangementTask?.value
  #expect(handedOver)
  #expect(divider.mode == .collapsed && !divider.revealedForArrangement)
}

@MainActor @Test func compactEditStopsWhenTheHiddenGroupCannotBeKeptHidden() throws {
  let bar = try compactBarForEditing()
  defer { release(bar) }
  let divider = bar.0
  divider.applicationMode = true
  divider.start()
  divider.collapseIfExpanded()
  #expect(divider.mode == .collapsed && divider.hidingPrivate)
  // From now on every visibility request is refused before it reaches the system.
  divider.ownerIdentifier = { nil }
  #expect(!divider.revealForArrangement())
  // The edit must not go on with the hidden group shown and open to being moved.
  #expect(divider.mode == .expanded && !divider.revealedForArrangement && !divider.hidingPrivate)
  // The reason stays for the user instead of being erased by the edit.
  #expect(divider.recovery != nil)
}

@MainActor @Test func compactRemovingTheGroupsEndsTheArrangementAndKeepsTheBarExpanded() async throws {
  let bar = try compactBarForEditing()
  defer { release(bar) }
  let divider = bar.0
  #expect(divider.applyCompactGroups(grouped: true, reveal: true))
  // The user removes the last collapsed application while the icons are shown.
  #expect(divider.applyCompactGroups(grouped: false))
  #expect(divider.mode == .expanded && !divider.revealedForArrangement)
  divider.scheduleArrangement(delay: .milliseconds(10)) {}
  await divider.arrangementTask?.value
  // With nothing left to collapse the bar must stay as the user left it.
  #expect(divider.mode == .expanded && !divider.revealedForArrangement)
}

@MainActor @Test func compactQuickReexpandCancelsPendingOrderRepairWithoutSpendingAnAttempt() async throws {
  let bar = try collapsedBarWithReader { row(["cloud", "pin", "owner", "music", "mail"]) }
  defer { release((bar.0, bar.1, bar.2)) }
  let divider = bar.0
  divider.expand()
  try await Task.sleep(for: .milliseconds(700))
  #expect(bar.reads() == 1)
  divider.collapseIfExpanded()
  try await Task.sleep(for: .milliseconds(300))
  divider.expand()
  try await Task.sleep(for: .milliseconds(1500))
  #expect(bar.repairs() == 0 && divider.orderRepair.attempts == 0)
}

@MainActor @Test func compactBusyAppPostponesBackgroundOrderRepairWithoutFlashing() async throws {
  let bar = try collapsedBarWithReader { row(["cloud", "pin", "owner", "music", "mail"]) }
  defer { release((bar.0, bar.1, bar.2)) }
  let divider = bar.0
  var idle = false
  divider.canRepairOrder = { idle }
  divider.expand()
  try await Task.sleep(for: .milliseconds(700))
  divider.collapseIfExpanded()
  try await Task.sleep(for: .milliseconds(1600))
  #expect(bar.repairs() == 0 && divider.orderRepair.attempts == 0 && divider.orderRepair.canSchedule)
  idle = true
  try await Task.sleep(for: .milliseconds(750))
  #expect(bar.repairs() == 1 && divider.orderRepair.attempts == 1)
}

@MainActor @Test func compactKeepOpenExpandDoesNotInspectRevealedOrder() async throws {
  let bar = try collapsedBarWithReader { row(["cloud", "pin", "owner", "music", "mail"]) }
  defer { release((bar.0, bar.1, bar.2)) }
  bar.0.hold()
  try await Task.sleep(for: .milliseconds(700))
  #expect(bar.reads() == 0 && !bar.0.orderRepair.needed)
}

@Test func barPlacementEvaluateConvergesImmediatelyWhenHeadlessAppsHaveNoPendingIcons() {
  var samples = BarPlacementSamples()
  let partial = [
    BarPlacement(bundle: "owner", pid: 1, frame: CGRect(x: 0, y: 3, width: 28, height: 24)),
    BarPlacement(bundle: "pin", pid: 2, frame: CGRect(x: 32, y: 3, width: 28, height: 24)),
    BarPlacement(bundle: "cloud", pid: 3, frame: CGRect(x: 64, y: 3, width: 28, height: 24)),
  ]
  // Running app 99 has no AXExtrasMenuBar children in transit, so do not burn retry cycles waiting for it.
  #expect(samples.evaluate(partial, pending: []) == .waiting)
  #expect(samples.evaluate(partial, pending: []) == .stable)
}

@Test func barPlacementEvaluateFollowsRealInTransitProgressAndConverges() {
  let base = [
    BarPlacement(bundle: "owner", pid: 1, frame: CGRect(x: 0, y: 3, width: 28, height: 24)),
    BarPlacement(bundle: "pin", pid: 2, frame: CGRect(x: 32, y: 3, width: 28, height: 24)),
  ]
  let with3 = base + [BarPlacement(bundle: "cloud", pid: 3, frame: CGRect(x: 64, y: 3, width: 28, height: 24))]
  let with34 = with3 + [BarPlacement(bundle: "mail", pid: 4, frame: CGRect(x: 96, y: 3, width: 28, height: 24))]
  let with345 = with34 + [BarPlacement(bundle: "music", pid: 5, frame: CGRect(x: 128, y: 3, width: 28, height: 24))]

  var shrinking = BarPlacementSamples()
  #expect(shrinking.evaluate(base, pending: [3, 4, 5]) == .waiting)
  #expect(shrinking.evaluate(with3, pending: [4, 5]) == .waiting)
  #expect(shrinking.evaluate(with34, pending: [5]) == .waiting)
  #expect(shrinking.evaluate(with345, pending: []) == .waiting)
  #expect(shrinking.evaluate(with345, pending: []) == .stable)

  // Oscillating pending counts must not reset the stall budget because lowestPendingCount only decreases.
  var oscillating = BarPlacementSamples()
  #expect(oscillating.evaluate(with3, pending: [4, 5]) == .waiting)
  #expect(oscillating.evaluate(with34, pending: [5]) == .waiting)
  #expect(oscillating.evaluate(with3, pending: [4, 5]) == .waiting)
  #expect(oscillating.evaluate(with34, pending: [5]) == .waiting)
  #expect(oscillating.evaluate(with3, pending: [4, 5]) == .waiting)
  #expect(oscillating.evaluate(with3, pending: [4, 5]) == .unresolved)
}

@Test func barPlacementNeverConfirmsAVisibleSubsetWhileAnIconIsStillPending() {
  let pinnedOnly = [
    BarPlacement(bundle: "owner", pid: 1, frame: CGRect(x: 0, y: 3, width: 28, height: 24)),
    BarPlacement(bundle: "pin", pid: 2, frame: CGRect(x: 32, y: 3, width: 28, height: 24)),
  ]
  let partial = pinnedOnly + [
    BarPlacement(bundle: "cloud", pid: 3, frame: CGRect(x: 64, y: 3, width: 28, height: 24)),
  ]
  for visible in [pinnedOnly, partial] {
    var stuck = BarPlacementSamples()
    // A second extra may be pending even when its process already has a visible icon.
    let outcomes = (0..<5).map { _ in stuck.evaluate(visible, pending: [3]) }
    #expect(outcomes == [.waiting, .waiting, .waiting, .waiting, .unresolved])
  }
}

@MainActor @Test(arguments: [false, true])
func barSavedOrderSkipsAnUnobservableReveal(pending: Bool) async throws {
  let pinnedOnly = row(["pin", "owner"])
  #expect(BarPlacement.matchesSavedOrder(pinnedOnly, rules: groups, owner: "owner") == true)
  #expect(BarPlacement.matchesSavedOrder(pinnedOnly, rules: groups, owner: "owner", requireNormal: true) == nil)

  let bar = try collapsedBarWithReader { pending ? nil : pinnedOnly }
  defer { release((bar.0, bar.1, bar.2)) }
  let divider = bar.0
  divider.orderRepair.revealed(ordered: false)
  #expect(divider.orderRepair.needed)
  divider.expand()
  try await Task.sleep(for: .milliseconds(700))
  #expect(bar.reads() == 1 && divider.orderRepair.needed)
}

@Test func barRulesPlacingPreservesMixedCaseBundleIDs() throws {
  let rules = BarRules([
    "arrOfNormalHidden": ["微信 >>> com.tencent.xinWeChat", "邮件 >>> com.example.MailApp"],
  ])
  let visible = [
    Target(pid: 1, name: "微信", detail: "", appOnly: false, bundle: "com.tencent.xinWeChat"),
    Target(pid: 2, name: "邮件", detail: "", appOnly: false, bundle: "com.example.MailApp"),
  ]
  let updated = try rules.placing(visible[1], in: .ordinary, before: "com.tencent.xinWeChat", visible: visible)
  let plist = try PropertyListSerialization.propertyList(from: updated.encoded(), format: nil) as? [String: [String]]
  let order = try #require(plist?["arrOfAlwaysDisplay"])
  #expect(order.contains { $0.hasSuffix(">>> com.tencent.xinWeChat") })
  #expect(order.contains { $0.hasSuffix(">>> com.example.MailApp") })
}
