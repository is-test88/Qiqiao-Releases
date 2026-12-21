import AppKit
import os

let placementLog = Logger(subsystem: "io.github.is-test88.Qiqiao", category: "BarPlacement")

enum BarPlacementTrigger: Equatable, Sendable {
  case explicitEdit
  case routineReveal
  case routineCollapse
  case visibilityRestore
  case showAllRecovery
  /// A routine reveal found the collapsed group out of place. It is put back
  /// after the next collapse, without a message.
  case orderRepair

  // Only explicit user edits to grouping, ordering, or saved layouts, and a
  // repair of that order, may synthesize Command-drags. Routine
  // reveal/collapse, background visibility refresh, and emergency recovery
  // change visibility without rewriting the user's persistent system menu bar
  // order.
  func allowsPhysicalReorder(compact: Bool) -> Bool {
    switch self {
    case .explicitEdit, .orderRepair:
      return true
    case .routineReveal, .routineCollapse, .visibilityRestore, .showAllRecovery:
      return false
    }
  }

  // A collapsed icon can only be moved while it is on screen. These show the
  // ordinary group first and hide it again when the arrangement ends.
  var returnsToGroups: Bool { self == .explicitEdit || self == .orderRepair }
  var informsUser: Bool { self == .explicitEdit }
}

// Frames are read again after every move. Neither the saved order nor a sent
// mouse event proves that the corresponding item moved on the system bar.
struct BarPlacement: Equatable, Sendable {
  static let arrow = "\u{0}arrow"
  static let lock = "\u{0}lock"
  let bundle: String
  let pid: pid_t
  let frame: CGRect

  // The compact bar can retain AX frames for hidden icons. They are not
  // valid drag targets until their group is visible again.
  static func participates(_ bundle: String, rules: BarRules, mode: DividerMode, hidingPrivate: Bool) -> Bool {
    switch rules.section(bundle) {
    case .always: return true
    case .ordinary: return mode != .collapsed
    case .privateItems: return mode != .collapsed && !hidingPrivate
    }
  }

  static func ordered(_ items: [Self], rules: BarRules, owner: String) -> [Self] {
    func key(_ item: Self) -> (Int, Int) {
      if item.bundle == lock { return (1, 0) }
      if item.bundle == arrow { return (3, 0) }
      let position = rules.position(of: item.bundle)?.index ?? Int.max
      if item.bundle.lowercased() == owner.lowercased() { return (4, position) }
      switch rules.section(item.bundle) {
      case .privateItems: return (0, position)
      case .ordinary: return (2, position)
      case .always: return (4, position)
      }
    }
    let ranked = items.sorted { key($0) < key($1) }
    // With a physical spacer the divider is the boundary. On the compact bar
    // insert the entire revealed block at Qiqiao's slot among the pinned items.
    guard !items.contains(where: { $0.bundle == arrow || $0.bundle == lock }),
      let anchor = ranked.firstIndex(where: { $0.bundle.lowercased() == owner.lowercased() }),
      let firstPinned = ranked.firstIndex(where: { key($0).0 == 4 }), firstPinned < anchor
    else { return ranked }
    return Array(ranked[firstPinned..<anchor] + ranked[..<firstPinned] + ranked[anchor...])
  }

  // The window of a hosted icon is a slot a little taller than the menu bar
  // and can start one point above the display. It is still part of the bar.
  static func hosted(_ frame: CGRect, on display: ShotDisplay) -> Bool {
    BarSystemItem.validFrame(frame) && frame.minX >= display.quartz.minX - 1
      && frame.maxX <= display.quartz.maxX + 1 && frame.minY >= display.quartz.minY - 4
      && frame.minY - display.quartz.minY < 12
  }

  // A routine reveal only reads. `nil` when Qiqiao is not on this display,
  // or when `requireNormal` is set and no ordinary-group icon has appeared yet.
  static func matchesSavedOrder(
    _ items: [Self], rules: BarRules, owner: String, requireNormal: Bool = false
  ) -> Bool? {
    guard items.contains(where: { $0.bundle.lowercased() == owner.lowercased() }) else { return nil }
    // The hidden group is shown by "show all" and is never moved into place.
    let movable = items.filter { rules.section($0.bundle) != .privateItems }
    if requireNormal, !movable.contains(where: { rules.section($0.bundle) == .ordinary }) {
      return nil
    }
    return movable.map(\.bundle) == ordered(movable, rules: rules, owner: owner).map(\.bundle)
  }

  // On spacer-based systems every window to the left will disappear, even
  // when the corresponding application did not return an accessibility item.
  static func verifiedLeftSide(_ items: [Self], arrow: CGRect, windows: [[String: Any]],
    hostedOwner: (pid_t, CGPoint) -> pid_t? = { _, _ in nil }) -> Bool {
    for window in windows {
      guard let level = window[kCGWindowLayer as String] as? Int32,
        level == CGWindowLevelForKey(.statusWindow),
        let bounds = window[kCGWindowBounds as String] as? NSDictionary,
        let frame = CGRect(dictionaryRepresentation: bounds), BarSystemItem.validFrame(frame),
        frame.midX < arrow.midX, abs(frame.midY - arrow.midY) < 6 else { continue }
      guard let pid = window[kCGWindowOwnerPID as String] as? pid_t,
        let match = items.first(where: { abs($0.frame.midX - frame.midX) < 5 }),
        pid == match.pid || hostedOwner(pid, CGPoint(x: frame.midX, y: frame.midY)) == match.pid
      else { return false }
    }
    return true
  }

  static func step(_ items: [Self], desired: [String]) -> (source: pid_t, move: BarBoundary)? {
    guard items.count == desired.count,
      let i = items.indices.first(where: { items[$0].bundle != desired[$0] }),
      let j = items.indices.first(where: { $0 > i && items[$0].bundle == desired[i] })
    else { return nil }
    // Revealing a group often swaps two intact runs. Move the shorter run,
    // one icon at a time, without disturbing either run's internal order.
    // Recompute after each system readback, never queue drags to stale points.
    func swappedEnd() -> Int? {
      guard !desired.contains(arrow), !desired.contains(lock),
        let split = desired[i...].firstIndex(of: items[i].bundle), split > j else { return nil }
      let end = split + (j - i)
      guard end <= items.count,
        items[j..<end].lazy.map(\.bundle).elementsEqual(desired[i..<split]),
        items[i..<j].lazy.map(\.bundle).elementsEqual(desired[split..<end]) else { return nil }
      return end - 1
    }
    if let end = swappedEnd() {
      let from = items[j - 1], to = items[end]
      guard to.frame.minX >= from.frame.maxX - 3, abs(from.frame.midY - to.frame.midY) < 5 else { return nil }
      return (from.pid, BarBoundary(start: CGPoint(x: from.frame.midX, y: from.frame.midY),
        end: CGPoint(x: to.frame.maxX - to.frame.width * 0.35, y: to.frame.midY), neighbor: to.pid))
    }
    let from = items[j], to = items[i]
    guard from.frame.minX >= to.frame.maxX - 3,
      abs(from.frame.midY - to.frame.midY) < 5 else { return nil }
    return (from.pid, BarBoundary(start: CGPoint(x: from.frame.midX, y: from.frame.midY),
      end: CGPoint(x: to.frame.minX + to.frame.width * 0.35, y: to.frame.midY), neighbor: to.pid))
  }
}

// Wait through the reveal animation and never decide based on a single
// reading. An app may stay running without a menu extra, so retries are bounded.
struct BarPlacementSamples {
  private(set) var previous: [BarPlacement]?
  private var retries = 4
  private var lowestPendingCount: Int?
  private var pendingOrder: [String]?
  private var settling = 0

  enum Stability: Equatable { case waiting, stable, unresolved }

  mutating func reset() { previous = nil }

  mutating func moved(from order: [String]) {
    reset()
    pendingOrder = order
    settling = 3
  }

  // AX can return the same pre-drag frames for multiple reads after mouse-up.
  // Give the animation time to settle without ever repeating a stale drag.
  enum Readback { case wait, ready, unchanged }
  mutating func readback(_ order: [String]) -> Readback {
    guard order == pendingOrder else { return .ready }
    guard settling > 0 else { return .unchanged }
    settling -= 1
    return .wait
  }

  mutating func evaluate(_ items: [BarPlacement], pending: Set<pid_t>) -> Stability {
    if !pending.isEmpty {
      reset()
      if lowestPendingCount.map({ pending.count < $0 }) ?? true {
        lowestPendingCount = pending.count
        retries = 4
      }
      guard retries > 0 else { return .unresolved }
      retries -= 1
      return .waiting
    }
    defer { previous = items }
    guard previous == items else { return .waiting }
    lowestPendingCount = nil
    return .stable
  }
}

extension Model {
  // Icons on Qiqiao's display that an edit or a repair may move: third-party
  // items that take part in the current state, our own entry and substitutes.
  // Reading never moves anything. The caller stops when Qiqiao itself is
  // missing from the result.
  func revealedPlacements(rules: BarRules, screen: NSScreen, display: ShotDisplay) async -> [BarPlacement]? {
    let visible = Catalog.running(true).filter {
      !$0.bundle.isEmpty && !$0.bundle.lowercased().hasPrefix("com.apple.")
        && BarPlacement.participates(
          $0.bundle, rules: rules, mode: .expanded, hidingPrivate: divider.hidingPrivate)
    }
    let scan = await Desktop().placementScan(visible, on: display)
    guard !divider.visibilityTransitioning, display.current,
      !visible.contains(where: { scan.pending.contains($0.pid) && rules.section($0.bundle) == .ordinary })
    else { return nil }
    var items = scan.visible
    let owner = divider.ownerIdentifier() ?? Bundle.main.bundleIdentifier ?? ""
    for (key, entry) in divider.placementItems {
      guard let entry else { continue }
      if divider.compact && key != owner && items.contains(where: { $0.bundle == key }) { continue }
      guard let window = entry.button?.window, window.screen === screen else { continue }
      let frame = CGRect(
        x: display.quartz.minX + window.frame.minX - screen.frame.minX,
        y: display.quartz.minY + screen.frame.maxY - window.frame.maxY,
        width: window.frame.width, height: window.frame.height)
      guard BarPlacement.hosted(frame, on: display) else { continue }
      items.append(.init(bundle: key, pid: getpid(), frame: frame))
    }
    items.sort { $0.frame.minX < $1.frame.minX }
    return items
  }

  // Visibility changes (launch, app lifecycle, reveal/collapse, display wake)
  // never synthesize drags to rewrite the system menu bar order.
  func restoreVisibleOrder(trigger: BarPlacementTrigger = .visibilityRestore) {
    guard trigger.allowsPhysicalReorder(compact: divider.compact),
      divider.compact, !divider.arranging, !AppEnvironment.sandboxed,
      let rules = catalog.barLibrary.layouts.selected?.rules else { return }
    if divider.automaticExpansion && !rules.normal.isEmpty {
      arrangeStatusItems(trigger: trigger)
    } else if !rules.always.isEmpty && (divider.mode == .collapsed || (rules.hidden.isEmpty && rules.normal.isEmpty)) {
      arrangeStatusItems(trigger: trigger, restoring: divider.mode)
    }
  }

  func arrangeStatusItems(trigger: BarPlacementTrigger = .explicitEdit, restoring: DividerMode? = nil) {
    guard !AppEnvironment.sandboxed else { return }
    let compact = divider.compact
    guard trigger.allowsPhysicalReorder(compact: compact) else { return }
    let onReveal = trigger == .routineReveal
    // An edit or a repair owns the bar: it shows the collapsed group while the
    // icons move and hides the group again when it ends.
    let owns = trigger.returnsToGroups
    if trigger == .orderRepair {
      guard !busy, editing == nil, scrolling == nil,
        !divider.menuTracking, !divider.movingStatusItem,
        BarBoundary.idle, AXIsProcessTrusted(), CGPreflightPostEventAccess()
      else { return }
    }
    divider.cancelArrangement()
    guard !catalog.barStorage.blocksList, let owner = Bundle.main.bundleIdentifier,
      let rules = catalog.barLibrary.layouts.selected?.rules else { return }
    if trigger == .explicitEdit { divider.orderRepair.edited() }
    let revision = catalog.barLibrary.revision
    let hidden = BarVisibilityPlan(running: [], hidden: rules.hidden, owner: owner) != nil
    let movable = BarVisibilityPlan(running: [], hidden: rules.normal, owner: owner) != nil
    let grouped = hidden || movable
    // Collapsed icons can only be moved while they are on screen. Without the
    // permissions to move them the edit only applies the groups, as before.
    let staging = compact && owns && restoring == nil && movable
      && AXIsProcessTrusted() && CGPreflightPostEventAccess()
    if compact && !onReveal && restoring == nil {
      if !grouped || !staging || divider.mode != .expanded || (hidden && !divider.hidingPrivate) {
        guard divider.applyCompactGroups(grouped: grouped, reveal: false) else { return }
      }
      if grouped && statusClick == .menu { useBarPopover = false; clickForBar = true }
    }
    let preRevealMode = divider.mode
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
      if restoring == nil && !onReveal && trigger != .orderRepair {
        say("排列图标需要开启辅助功能权限")
      }
      return
    }
    let revealing = onReveal || restoring == .expanded || staging
    divider.scheduleArrangement(delay: .milliseconds(revealing ? 60 : 400)) { [weak self] in
      guard let self, catalog.barLibrary.revision == revision else { return }
      for _ in 0..<40 where !BarBoundary.idle || divider.movingStatusItem {
        do { try await Task.sleep(for: .milliseconds(125)) } catch { return }
      }
      guard !Task.isCancelled, catalog.barLibrary.revision == revision else { return }
      guard BarBoundary.idle, !divider.movingStatusItem else {
        if trigger.informsUser { say("图标尚未排好，请松开按键后再试") }
        return
      }
      let orderOnly = !grouped && divider.mode == .off
      if compact {
        guard divider.mode == (restoring ?? preRevealMode) else { return }
        if staging {
          guard divider.revealForArrangement() else { return }
        }
      } else if !orderOnly {
        if divider.mode == .off { divider.start() }
        guard divider.mode != .off else { return }
        divider.expand(automatic: false)
      }
      if !compact && !orderOnly {
        if hidden {
          if divider.privateMode == .off { divider.addPrivateDivider() }
          else { divider.showPrivateItems() }
        } else if divider.privateMode != .off { divider.removePrivateDivider() }
      }
      let expectedMode = compact ? divider.mode : (orderOnly ? DividerMode.off : .expanded)
      let scanner = Desktop()
      var samples = BarPlacementSamples()
      var moves = 0
      let deadline = ContinuousClock.now + .seconds(30)
      @MainActor func valid() -> Bool {
        !Task.isCancelled && !busy && editing == nil && scrolling == nil && (!onReveal || divider.automaticExpansion) &&
          divider.placementReady(in: expectedMode) && catalog.barLibrary.revision == revision &&
          AXIsProcessTrusted() && ContinuousClock.now < deadline
      }
      @MainActor func stop(line: Int = #line) {
        placementLog.notice("Order unconfirmed at checkpoint \(line), moves=\(moves)")
        // The owning task returns the bar to its groups in scheduleArrangement's
        // token-checked cleanup. A cancelled scan must not collapse a newer edit.
        guard !Task.isCancelled, !onReveal || divider.automaticExpansion else { return }
        guard restoring == nil && !onReveal else { return }
        if !compact && divider.privateMode == .collapsed { divider.showPrivateItems() }
        if trigger.informsUser { say("图标没排好，可按住 ⌘ 拖动调整") }
      }
      var attaching = 0
      var revealWait = 0
      scan: while !Task.isCancelled {
        let delay = compact ? (samples.previous == nil ? 130 : 75) : (samples.previous == nil ? 450 : 120)
        do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
        guard valid(), let screen = divider.anchor?.button?.window?.screen,
          let display = ShotDisplay.read(screen), display.current else { stop(); return }
        if !BarBoundary.idle || (compact && divider.visibilityTransitioning) {
          samples.reset()
          continue
        }
        let apps = Catalog.running(true)
        var items: [BarPlacement] = []
        var pending = Set<pid_t>()
        var systemLeft = CGFloat.infinity
        if compact {
          let visible = apps.filter {
            !$0.bundle.isEmpty && !$0.bundle.lowercased().hasPrefix("com.apple.") &&
              BarPlacement.participates($0.bundle, rules: rules, mode: expectedMode, hidingPrivate: divider.hidingPrivate)
          }
          let scan = await scanner.placementScan(visible, on: display)
          items = scan.visible
          if revealing {
            pending = Set(visible.filter {
              scan.pending.contains($0.pid) && rules.section($0.bundle) == .ordinary
            }.map(\.pid))
          }
        } else {
          let rows = await scanner.scan(apps, bar: true)
          for row in rows {
            guard let f = row.bounds, display.quartz.contains(f), f.minY - display.quartz.minY < 12,
              BarSystemItem.validFrame(f) else { continue }
            if row.bundle.lowercased().hasPrefix("com.apple.") || row.bundle.isEmpty {
              systemLeft = min(systemLeft, f.midX)
              continue
            }
            guard NSRunningApplication(processIdentifier: row.pid)?.processStartDate == row.launched else {
              stop(); return
            }
            items.append(.init(bundle: row.bundle, pid: row.pid, frame: f))
          }
        }
        guard valid(), display.current, divider.anchor?.button?.window?.screen === screen else { stop(); return }
        for (key, entry) in divider.placementItems {
          guard let entry else { continue }
          // A native icon can reappear before its temporary entry is removed.
          if compact && key != owner && items.contains(where: { $0.bundle == key }) { continue }
          if compact, attaching < 5, entry.button?.window?.screen == nil || entry.button?.window?.frame.height == 0 {
            attaching += 1
            samples.reset()
            continue scan
          }
          guard let w = entry.button?.window, w.screen === screen else { stop(); return }
          let f = CGRect(x: display.quartz.minX + w.frame.minX - screen.frame.minX,
            y: display.quartz.minY + screen.frame.maxY - w.frame.maxY, width: w.frame.width, height: w.frame.height)
          guard BarPlacement.hosted(f, on: display) else { stop(); return }
          items.append(.init(bundle: key, pid: getpid(), frame: f))
        }
        items.sort { $0.frame.minX < $1.frame.minX }
        guard items.contains(where: { $0.bundle == owner }),
          orderOnly || divider.compact || (items.contains(where: { $0.bundle == BarPlacement.arrow })
            && (!hidden || items.contains(where: { $0.bundle == BarPlacement.lock }))) else { stop(); return }
        guard BarBoundary.idle, !compact || !divider.visibilityTransitioning else {
          samples.reset()
          continue
        }
        switch samples.evaluate(items, pending: pending) {
        case .waiting: continue
        case .unresolved:
          placementLog.notice("Revealed items stayed pending: pending=\(pending.count), visible=\(items.count)")
          stop()
          return
        case .stable: break
        }
        let order = items.map(\.bundle)
        let target = BarPlacement.ordered(items, rules: rules, owner: owner).map(\.bundle)
        if order == target {
          let index = order.firstIndex(of: owner) ?? -1
          let ordinaryVisible = items.contains { rules.section($0.bundle) == .ordinary }
          if compact && movable && !ordinaryVisible {
            placementLog.notice("Visible order matched; no ordinary-group icon on this display")
          } else {
            placementLog.notice("Order matched: count=\(order.count), ownerIndex=\(index), moves=\(moves)")
          }
          if compact {
            if trigger == .explicitEdit && (!movable || ordinaryVisible) {
              divider.orderRepair.revealed(ordered: true)
            }
            return
          }
          if grouped {
            guard items.contains(where: { $0.pid != getpid() && rules.section($0.bundle) != .always }) else {
              say("暂未找到要收起的图标，已保持展开")
              return
            }
            guard let arrow = items.first(where: { $0.bundle == BarPlacement.arrow }),
              systemLeft >= arrow.frame.midX,
              BarPlacement.verifiedLeftSide(items, arrow: arrow.frame, windows: WindowSurface.onScreenRows(),
                hostedOwner: { pid, point in
                  guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.lowercased() == "com.apple.controlcenter"
                  else { return nil }
                  return BarBoundary.owner(point)
                })
            else { stop(); return }
            if hidden {
              divider.hidePrivateItems()
              guard divider.privateMode == .collapsed else { stop(); return }
              do { try await Task.sleep(for: .milliseconds(520)) } catch { return }
              guard valid(), divider.privateMode == .collapsed else { stop(); return }
            }
            divider.collapseIfExpanded()
            do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
            guard !Task.isCancelled, catalog.barLibrary.revision == revision else { return }
            guard divider.mode == .collapsed else { stop(); return }
            if statusClick == .menu { useBarPopover = false; clickForBar = true }
          }
          say(grouped ? "已收起" : "已排列图标")
          return
        }
        let currentIndex = order.firstIndex(of: owner) ?? -1
        let wantedIndex = target.firstIndex(of: owner) ?? -1
        placementLog.notice("Order mismatch: count=\(order.count), ownerIndex=\(currentIndex), expected=\(wantedIndex)")
        switch samples.readback(order) {
        case .wait: continue
        case .unchanged: stop(); return
        case .ready: break
        }
        guard moves < items.count,
          let step = BarPlacement.step(items, desired: target) else { stop(); return }
        if compact, revealing, moves == 0, revealWait < 6, BarBoundary.idle,
          BarBoundary.owner(step.move.start) != step.source
            || BarBoundary.owner(step.move.end) != step.move.neighbor
        {
          revealWait += 1
          samples.reset()
          continue
        }
        divider.movingStatusItem = true
        let moved = await step.move.perform(source: step.source)
        divider.movingStatusItem = false
        guard moved else { stop(); return }
        moves += 1
        samples.moved(from: order)
      }
    }
  }
}
