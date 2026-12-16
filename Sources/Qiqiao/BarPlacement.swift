import AppKit
import os

private let placementLog = Logger(subsystem: "io.github.is-test88.Qiqiao", category: "BarPlacement")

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
    return items.sorted { key($0) < key($1) }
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
    let from = items[j], to = items[i]
    guard from.frame.minX >= to.frame.maxX - 3,
      abs(from.frame.midY - to.frame.midY) < 5 else { return nil }
    return (from.pid, BarBoundary(start: CGPoint(x: from.frame.midX, y: from.frame.midY),
      end: CGPoint(x: to.frame.minX + to.frame.width * 0.35, y: to.frame.midY), neighbor: to.pid))
  }
}

extension Model {
  // Restore only the visible subset. Never expand a collapsed group or
  // interrupt an explicit edit just to reconcile an application relaunch.
  func restoreVisibleOrder() {
    guard divider.compact, !divider.arranging, !AppEnvironment.sandboxed,
      let rules = catalog.barLibrary.layouts.selected?.rules, !rules.always.isEmpty,
      divider.mode == .collapsed || (rules.hidden.isEmpty && rules.normal.isEmpty)
    else { return }
    arrangeStatusItems(restoring: divider.mode)
  }

  func arrangeStatusItems(onReveal: Bool = false, restoring: DividerMode? = nil) {
    guard !AppEnvironment.sandboxed else { return }
    divider.cancelArrangement()
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess(), !catalog.barStorage.blocksList,
      let owner = Bundle.main.bundleIdentifier else {
      divider.orderUnconfirmed = true
      if restoring == nil { say("请确认辅助功能已开启，等待图标加载完毕再试") }
      return
    }
    guard let rules = catalog.barLibrary.layouts.selected?.rules else { return }
    let revision = catalog.barLibrary.revision
    let hidden = BarVisibilityPlan(running: [], hidden: rules.hidden, owner: owner) != nil
    let grouped = hidden || BarVisibilityPlan(running: [], hidden: rules.normal, owner: owner) != nil
    if restoring == nil { divider.orderUnconfirmed = true }
    divider.scheduleArrangement { [weak self] in
      guard let self, catalog.barLibrary.revision == revision else { return }
      for _ in 0..<40 where !BarBoundary.idle {
        do { try await Task.sleep(for: .milliseconds(125)) } catch { return }
      }
      guard !Task.isCancelled, catalog.barLibrary.revision == revision else { return }
      guard BarBoundary.idle else {
        if restoring == nil { say("已保留分组，鼠标或键盘正在使用，暂未排列") }
        return
      }
      let orderOnly = !grouped && divider.mode == .off
      if let restoring {
        guard divider.mode == restoring else { return }
      } else if onReveal {
        guard divider.compact, divider.automaticExpansion else { return }
      } else if !orderOnly {
        if divider.compact && !divider.applicationMode { divider.applicationMode = true }
        if divider.mode == .off { divider.start() }
        guard divider.mode != .off else { return }
        divider.expand(automatic: false)
      }
      if !divider.compact && !orderOnly {
        if hidden {
          if divider.privateMode == .off { divider.addPrivateDivider() }
          else { divider.showPrivateItems() }
        } else if divider.privateMode != .off { divider.removePrivateDivider() }
      }
      let expectedMode = restoring ?? (orderOnly ? DividerMode.off : .expanded)
      let scanner = Desktop()
      var desired: [String]?
      var previous: [BarPlacement]?
      var lastOrder: [String]?
      var moves = 0
      let deadline = ContinuousClock.now + .seconds(30)
      @MainActor func valid() -> Bool {
        !Task.isCancelled && !busy && editing == nil && scrolling == nil && (!onReveal || divider.automaticExpansion) &&
          divider.placementReady(in: expectedMode) && catalog.barLibrary.revision == revision &&
          AXIsProcessTrusted() && ContinuousClock.now < deadline
      }
      @MainActor func stop(line: Int = #line) {
        placementLog.notice("Order unconfirmed at checkpoint \(line), moves=\(moves)")
        guard !Task.isCancelled, !onReveal || divider.automaticExpansion else { return }
        divider.orderUnconfirmed = true
        guard restoring == nil else { return }
        if !divider.compact && divider.privateMode == .collapsed { divider.showPrivateItems() }
        say("未能完成排序，请确保菜单栏可见，或按住 ⌘ 手动拖动图标")
      }
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(previous == nil ? 450 : 120)) } catch { return }
        guard valid(), let screen = divider.anchor?.button?.window?.screen,
          let display = ShotDisplay.read(screen), display.current else { stop(); return }
        if !BarBoundary.idle { previous = nil; continue }
        let apps = Catalog.running(true)
        let rows = await scanner.scan(apps, bar: true)
        guard valid(), display.current, divider.anchor?.button?.window?.screen === screen else { stop(); return }
        var items: [BarPlacement] = []
        var systemLeft = CGFloat.infinity
        for row in rows {
          guard let f = row.bounds, display.quartz.contains(f), f.minY - display.quartz.minY < 12,
            BarSystemItem.validFrame(f) else { continue }
          if row.bundle.lowercased().hasPrefix("com.apple.") || row.bundle.isEmpty {
            systemLeft = min(systemLeft, f.midX)
            continue
          }
          if divider.compact && !BarPlacement.participates(row.bundle, rules: rules, mode: expectedMode,
            hidingPrivate: divider.hidingPrivate) { continue }
          guard NSRunningApplication(processIdentifier: row.pid)?.processStartDate == row.launched else {
            stop(); return
          }
          items.append(.init(bundle: row.bundle, pid: row.pid, frame: f))
        }
        for (key, entry) in divider.placementItems {
          guard let entry else { continue }
          guard let w = entry.button?.window, w.screen === screen else { stop(); return }
          let f = CGRect(x: display.quartz.minX + w.frame.minX - screen.frame.minX,
            y: display.quartz.minY + screen.frame.maxY - w.frame.maxY, width: w.frame.width, height: w.frame.height)
          guard display.quartz.contains(f), BarSystemItem.validFrame(f) else { stop(); return }
          items.append(.init(bundle: key, pid: getpid(), frame: f))
        }
        items.sort { $0.frame.minX < $1.frame.minX }
        guard items.contains(where: { $0.bundle == owner }),
          orderOnly || divider.compact || (items.contains(where: { $0.bundle == BarPlacement.arrow })
            && (!hidden || items.contains(where: { $0.bundle == BarPlacement.lock }))) else { stop(); return }
        if previous != items || !BarBoundary.idle { previous = items; continue }
        let order = items.map(\.bundle)
        let target = desired ?? BarPlacement.ordered(items, rules: rules, owner: owner).map(\.bundle)
        desired = target
        guard order.sorted() == target.sorted() else { stop(); return }
        if order == target {
          divider.orderUnconfirmed = false
          let index = order.firstIndex(of: owner) ?? -1
          placementLog.notice("Order matched: count=\(order.count), ownerIndex=\(index), moves=\(moves)")
          if onReveal || restoring != nil { return }
          if grouped {
            guard items.contains(where: { $0.pid != getpid() && rules.section($0.bundle) != .always }) else {
              say("暂未找到要收起的图标，已保持展开")
              return
            }
          }
          if !divider.compact, grouped {
            guard let arrow = items.first(where: { $0.bundle == BarPlacement.arrow }),
              systemLeft >= arrow.frame.midX,
              BarPlacement.verifiedLeftSide(items, arrow: arrow.frame, windows: WindowSurface.onScreenRows(),
                hostedOwner: { pid, point in
                  guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.lowercased() == "com.apple.controlcenter"
                  else { return nil }
                  return BarBoundary.owner(point)
                })
            else { stop(); return }
          }
          if grouped {
            if !divider.compact && hidden {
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
          say(grouped ? "已按顺序排列并收起" : "已排列菜单栏图标")
          return
        }
        divider.orderUnconfirmed = true
        let currentIndex = order.firstIndex(of: owner) ?? -1
        let wantedIndex = target.firstIndex(of: owner) ?? -1
        placementLog.notice("Order mismatch: count=\(order.count), ownerIndex=\(currentIndex), expected=\(wantedIndex)")
        guard order != lastOrder, moves < items.count,
          let step = BarPlacement.step(items, desired: target) else { stop(); return }
        divider.movingStatusItem = true
        let moved = await step.move.perform(source: step.source)
        divider.movingStatusItem = false
        guard moved else { stop(); return }
        moves += 1
        lastOrder = order
        previous = nil
      }
    }
  }
}
