import AppKit
import os

private let visibilityLog = Logger(subsystem: "io.github.is-test88.Qiqiao", category: "BarVisibility")

// On macOS 27 a large spacer competes with the system overflow menu.
// Match entire applications, never change menu bar defaults or icon positions.
struct BarVisibilityPlan: Equatable {
  let allowed: Set<String>
  let hasTargets: Bool
  let excluded: Set<String>
  fileprivate let pinned: Set<String>

  // The system can suppress non-installed extras even when explicitly allowed.
  // Only offer a replacement for a user-pinned, currently running application.
  func canSubstitute(_ bundle: String, at location: URL?) -> Bool {
    guard pinned.contains(bundle.lowercased()), let location else { return false }
    let path = location.standardizedFileURL.path
    return !path.hasPrefix("/Applications/") && !path.hasPrefix("/System/Applications/")
  }

  // An allowlisted app can run from any location. Check the running identity
  // before applying and the actual surviving icons afterwards.
  func protectsItem(bundle: String?) -> Bool {
    guard let bundle, !bundle.isEmpty else { return false }
    let id = bundle.lowercased()
    return excluded.contains(id) || id.hasPrefix("com.apple.") || allowed.contains(bundle)
  }

  init?(running: [String], hidden: [String], owner: String, always: [String] = []) {
    let protected = owner.lowercased()
    let targets = Set(
      hidden.map { $0.lowercased() }.filter {
        !$0.isEmpty && !$0.hasPrefix("com.apple.") && $0 != protected
      })
    guard !targets.isEmpty, !owner.isEmpty,
      targets.isDisjoint(with: always.map { $0.lowercased() }) else { return nil }
    pinned = Set(always.map { $0.lowercased() }.filter {
      !$0.isEmpty && $0 != protected && !$0.hasPrefix("com.apple.")
    })
    excluded = targets
    hasTargets = running.contains { targets.contains($0.lowercased()) }
    allowed = Set(
      (running + always).filter {
        !$0.isEmpty
          && ($0.lowercased().hasPrefix("com.apple.") || !targets.contains($0.lowercased()))
      }
    ).union([owner])
  }
}

struct BarVisibilityUpdates {
  struct Refresh {
    let plan: BarVisibilityPlan
    let force: Bool
    let applied: @MainActor () -> Void
    let failed: @MainActor () -> Void
  }

  private var queued: Refresh?

  mutating func enqueue(_ refresh: Refresh, active: BarVisibilityPlan?) {
    // Preserve a display recovery request even if an application notification
    // supplies a newer plan while the current request is still settling.
    let force = refresh.force || queued?.force == true
    queued = force || refresh.plan != active
      ? Refresh(plan: refresh.plan, force: force, applied: refresh.applied, failed: refresh.failed)
      : nil
  }

  mutating func take() -> Refresh? {
    defer { queued = nil }
    return queued
  }
}

@MainActor final class BarVisibility: NSObject {
  private(set) var substitutes: [String: NSStatusItem] = [:]
  #if !QIQIAO_STORE
    private static let framework = dlopen(
      "/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore", RTLD_NOW)
    private var current: NSObject?
    private var previous: NSObject?
    private var request = UUID()
    private var plan: BarVisibilityPlan?
    private var audit: Task<Void, Never>?
    private var updates = BarVisibilityUpdates()
    private var substituteCheck: Task<Void, Never>?
    private var sources: [String: Target] = [:]

    private func removeSubstitutes(except retained: Set<String> = []) {
      for key in Set(substitutes.keys).subtracting(retained) {
        if let item = substitutes.removeValue(forKey: key) { NSStatusBar.system.removeStatusItem(item) }
        sources[key] = nil
      }
    }

    private func reconcile(_ next: BarVisibilityPlan) {
      substituteCheck?.cancel()
      guard !next.pinned.isEmpty else { removeSubstitutes(); return }
      let candidates = NSWorkspace.shared.runningApplications.compactMap { app -> Target? in
        guard let id = app.bundleIdentifier, next.pinned.contains(id.lowercased()),
          !app.isTerminated, app.activationPolicy != .prohibited,
          next.canSubstitute(id, at: app.bundleURL), let launched = app.processStartDate else { return nil }
        return Target(pid: app.processIdentifier, name: app.localizedName ?? id, detail: "",
          appOnly: true, bundle: id, launched: launched)
      }
      removeSubstitutes(except: Set(candidates.map(\.bundle)))
      guard !candidates.isEmpty else { return }
      substituteCheck = Task { [weak self] in
        let scanner = Desktop()
        for delay in [180, 600] {
          do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
          let visible = await scanner.placementRows(candidates)
          guard let self, !Task.isCancelled, plan == next, AXIsProcessTrusted() else { return }
          let missing = candidates.filter { app in
            !visible.contains(where: { $0.bundle == app.bundle }) &&
              NSRunningApplication(processIdentifier: app.pid)?.processStartDate == app.launched
          }
          removeSubstitutes(except: Set(missing.map(\.bundle)))
          var handled = Set<String>()
          for app in missing where handled.insert(app.bundle).inserted {
            if let existing = sources[app.bundle], existing.pid == app.pid,
              existing.launched == app.launched { continue }
            if let old = substitutes.removeValue(forKey: app.bundle) { NSStatusBar.system.removeStatusItem(old) }
            sources[app.bundle] = app
            let item = NSStatusBar.system.statusItem(withLength: 24)
            substitutes[app.bundle] = item
            let icon = NSRunningApplication(processIdentifier: app.pid)?.icon?.copy() as? NSImage
            icon?.size = NSSize(width: 18, height: 18)
            item.button?.image = icon ?? NSImage(systemSymbolName: "app", accessibilityDescription: app.name)
            item.button?.toolTip = app.name + "（七巧备用入口）"
            item.button?.setAccessibilityLabel(app.name)
            item.button?.target = self
            item.button?.action = #selector(openPinned(_:))
          }
        }
      }
    }

    @objc private func openPinned(_ sender: NSStatusBarButton) {
      guard let key = substitutes.first(where: { $0.value.button === sender })?.key,
        let app = sources[key] else { return }
      Task {
        let scanner = Desktop()
        let rows = await scanner.scan([app], bar: true)
        guard sources[key]?.id == app.id, let running = NSRunningApplication(processIdentifier: app.pid),
          running.bundleIdentifier == key, running.processStartDate == app.launched else { return }
        if rows.count == 1, await scanner.perform(rows[0], bar: true, input: nil) { return }
        // Never guess which of several extras to press.
        if sources[key]?.id == app.id { _ = running.activate() }
      }
    }

    // Inspect only status-item geometry and ownership. Window numbers may change
    // when a status item moves, so compare counts per surviving process.
    private func protectedCounts(_ plan: BarVisibilityPlan) -> [pid_t: Int]? {
      let levels = [CGWindowLevelForKey(.statusWindow), CGWindowLevelForKey(.mainMenuWindow)]
      var counts: [pid_t: Int] = [:]
      for row in WindowSurface.onScreenRows() {
        guard let layer = row[kCGWindowLayer as String] as? Int32, levels.contains(layer),
          let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
          let raw = row[kCGWindowBounds as String] as? NSDictionary,
          let frame = CGRect(dictionaryRepresentation: raw), (8...240).contains(frame.width),
          (12...60).contains(frame.height),
          let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { continue }
        // An unknown or unlisted neighbour cannot be preserved by an allowlist.
        // Refuse before changing the system bar, even for ungrouped items.
        guard plan.protectsItem(bundle: app.bundleIdentifier),
          let id = app.bundleIdentifier else { return nil }
        if id.lowercased().hasPrefix("com.apple.") || plan.excluded.contains(id.lowercased()) { continue }
        if plan.canSubstitute(id, at: app.bundleURL) && AXIsProcessTrusted() { continue }
        counts[pid, default: 0] += 1
      }
      return counts
    }
    private var deadline: Task<Void, Never>?

    private func release(_ token: NSObject?) {
      _ = token?.perform(NSSelectorFromString("invalidate"))
    }

    func clear() {
      updates = BarVisibilityUpdates()
      substituteCheck?.cancel()
      substituteCheck = nil
      removeSubstitutes()
      audit?.cancel()
      audit = nil
      request = UUID()
      deadline?.cancel()
      deadline = nil
      plan = nil
      release(previous)
      previous = nil
      release(current)
      current = nil
    }

    /// Returns true if any status item belonging to an excluded app in the active plan
    /// is currently visible on screen (e.g. exposed after display hot-plug or wake).
    var hasExposedExcludedItems: Bool {
      guard let activePlan = plan, !activePlan.excluded.isEmpty else { return false }
      let levels = [CGWindowLevelForKey(.statusWindow), CGWindowLevelForKey(.mainMenuWindow)]
      for row in WindowSurface.onScreenRows() {
        guard let layer = row[kCGWindowLayer as String] as? Int32, levels.contains(layer),
          let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
          let raw = row[kCGWindowBounds as String] as? NSDictionary,
          let frame = CGRect(dictionaryRepresentation: raw), (8...240).contains(frame.width),
          (12...60).contains(frame.height),
          let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
          let id = app.bundleIdentifier?.lowercased()
        else { continue }
        if activePlan.excluded.contains(id) { return true }
      }
      return false
    }

    var isTransitioning: Bool { deadline != nil }

    private func finish(_ applied: @MainActor () -> Void) {
      audit = nil
      guard let next = updates.take() else { applied(); return }
      if !apply(next.plan, force: next.force, applied: next.applied, failed: next.failed) {
        next.failed()
      }
    }

    static func shouldReapply(next: BarVisibilityPlan, current: BarVisibilityPlan?, force: Bool) -> Bool {
      force || next != current
    }

    // This non-public interface is isolated to the opt-in local macOS 27 build.
    // Check the complete ABI before calling. A change or a missing reply fails open.
    // `applied` runs once the groups are known to be hidden and audited: at once
    // when no active transition is needed, otherwise after the system accepts and
    // keeps the protected items intact.
    func apply(
      _ next: BarVisibilityPlan, force: Bool = false, applied: @escaping @MainActor () -> Void,
      failed: @escaping @MainActor () -> Void
    ) -> Bool {
      if !next.hasTargets {
        clear()
        applied()
        return true
      }
      if isTransitioning || audit != nil {
        updates.enqueue(.init(plan: next, force: force, applied: applied, failed: failed), active: plan)
        return true
      }
      if !Self.shouldReapply(next: next, current: plan, force: force) {
        // Even with an unchanged allowlist a pinned process can exit or relaunch.
        reconcile(next)
        applied()
        return true
      }
      let create = NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:")
      let start = NSSelectorFromString("activateWithConfiguration:completionHandler:")
      let stop = NSSelectorFromString("invalidate")
      guard !AppEnvironment.sandboxed,
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27,
        Self.framework != nil,
        let config: AnyClass = NSClassFromString("MBAssessmentModeConfiguration"),
        let assertion = NSClassFromString("MBAssessmentModeAssertion") as? NSObject.Type,
        let initializer = class_getInstanceMethod(config, create),
        let activate = class_getInstanceMethod(assertion, start),
        let invalidate = class_getInstanceMethod(assertion, stop),
        method_getTypeEncoding(initializer).map({ String(cString: $0) }) == "@32@0:8@16@24",
        method_getTypeEncoding(activate).map({ String(cString: $0) }) == "v32@0:8@16@?24",
        method_getTypeEncoding(invalidate).map({ String(cString: $0) }) == "v16@0:8",
        let instance = class_createInstance(config, 0)
      else { return false }

      typealias Create =
        @convention(c) (Unmanaged<AnyObject>, Selector, NSArray, NSArray) -> Unmanaged<AnyObject>?
      let initialize = unsafeBitCast(method_getImplementation(initializer), to: Create.self)
      let modules = (0...255).map { NSNumber(value: $0) }
      guard
        let configuration = initialize(
          .passRetained(instance as AnyObject), create, modules as NSArray,
          next.allowed.sorted() as NSArray)?.takeRetainedValue()
      else { return false }
      guard let before = protectedCounts(next) else { return false }
      let screenCount = NSScreen.screens.count
      if force {
        // Display hot-plug/unplug or wake can cause ControlCenter to drop the visual effect
        // of an active assertion without invalidating it. Tear down the stale assertion first
        // so MenuBarClientCore performs a genuine inactive->active transition.
        release(previous)
        previous = nil
        release(current)
        current = nil
        plan = nil
      }
      let token = assertion.init()
      let id = UUID()
      request = id
      plan = next
      previous = current
      current = token
      deadline = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
        guard let self, request == id else { return }
        visibilityLog.error("Timed out waiting for the menu bar visibility request.")
        clear()
        failed()
      }
      let reply: @convention(block) (NSError?) -> Void = { [weak self] error in
        let errorCode = error?.code
        Task { @MainActor in
          guard let self, self.request == id else { return }
          self.deadline?.cancel()
          self.deadline = nil
          self.request = UUID()
          if let errorCode {
            visibilityLog.error("System rejected the menu bar visibility request. code=\(errorCode)")
            self.clear()
            failed()
          } else {
            self.release(self.previous)
            self.previous = nil
            self.reconcile(next)
            guard !before.isEmpty else {
              self.finish(applied)
              return
            }
            self.audit = Task { [weak self] in
              for delay in [150, 350, 600] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, !Task.isCancelled, self.plan == next else { return }
                // Display hot-plug/unplug changes per-app status window counts across screens;
                // do not falsely treat a removed screen's duplicate status window as a hidden app.
                guard NSScreen.screens.count == screenCount else {
                  self.finish(applied)
                  return
                }
                guard let after = self.protectedCounts(next) else {
                  visibilityLog.error("Could not verify protected menu bar items.")
                  self.clear()
                  failed()
                  return
                }
                guard before.contains(where: { pid, count in
                  after[pid, default: 0] < count && NSRunningApplication(processIdentifier: pid)?.isTerminated == false
                }) else { continue }
                visibilityLog.error("A protected menu bar item disappeared after applying visibility.")
                self.clear()
                failed()
                return
              }
              guard let self, !Task.isCancelled, self.plan == next else { return }
              self.finish(applied)
            }
          }
        }
      }
      _ = token.perform(start, with: configuration, with: reply)
      return true
    }
  #else
    var isTransitioning: Bool { false }
    var hasExposedExcludedItems: Bool { false }
    func clear() {}
    func apply(
      _ next: BarVisibilityPlan, force: Bool = false, applied: @escaping @MainActor () -> Void,
      failed: @escaping @MainActor () -> Void
    ) -> Bool { false }
  #endif
}

@MainActor extension BarBoundary {
  static var idle: Bool {
    let flags = CGEventSource.flagsState(.combinedSessionState)
    return NSEvent.pressedMouseButtons == 0 && NSApp.modalWindow == nil
      && flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty
      && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .scrollWheel) > 0.20
      && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved) > 0.20
      && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDragged) > 0.20
      && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseUp) > 0.20
      && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) > 0.20
  }

  static func owner(_ point: CGPoint) -> pid_t? {
    var hit: AXUIElement?
    var pid: pid_t = 0
    var role: CFTypeRef?
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),
      Float(point.x), Float(point.y), &hit) == .success, let hit,
      AXUIElementCopyAttributeValue(hit, kAXRoleAttribute as CFString, &role) == .success,
      role as? String == kAXMenuBarItemRole,
      AXUIElementGetPid(hit, &pid) == .success else { return nil }
    return pid
  }

  func perform(source: pid_t = getpid()) async -> Bool {
    guard Self.idle, Self.owner(end) == neighbor, Self.owner(start) == source else {
      // A refused drag is otherwise indistinguishable from a user stopping it.
      placementLog.notice(
        "Drag refused: idle=\(Self.idle) startOwner=\(Self.owner(start) ?? -1) source=\(source) endOwner=\(Self.owner(end) ?? -1) neighbor=\(neighbor) start=\(start.x),\(start.y) end=\(end.x),\(end.y)")
      return false
    }
    guard Self.idle, !Task.isCancelled, let original = CGEvent(source: nil)?.location,
      let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                         mouseCursorPosition: start, mouseButton: .left),
      let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp,
                       mouseCursorPosition: start, mouseButton: .left) else { return false }
    let steps = min(24, max(6, Int(abs(end.x - start.x) / 4)))
    var point = start
    func userTookOver() -> Bool {
      guard let cursor = CGEvent(source: nil)?.location,
        abs(cursor.x - point.x) < 3, abs(cursor.y - point.y) < 3 else { return true }
      return CGEventSource.buttonState(.hidSystemState, button: .right)
        || CGEventSource.buttonState(.hidSystemState, button: .center)
        || [.keyDown, .flagsChanged, .scrollWheel, .mouseMoved].contains {
          CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) < 0.15
        }
    }
    var interrupted = false
    defer {
      up.location = interrupted ? start : point
      up.flags = []
      up.post(tap: .cghidEventTap)
      if !interrupted { CGWarpMouseCursorPosition(original) }
    }
    down.flags = .maskCommand
    down.post(tap: .cghidEventTap)
    for step in 1...steps {
      try? await Task.sleep(for: .milliseconds(step == 1 ? 110 : 14))
      guard !Task.isCancelled, !userTookOver() else {
        placementLog.notice("Drag stopped: cancelled=\(Task.isCancelled) pointerTakenOver=\(userTookOver()) step=\(step)")
        interrupted = true
        return false
      }
      point.x = start.x + (end.x - start.x) * CGFloat(step) / CGFloat(steps)
      guard let drag = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged,
        mouseCursorPosition: point, mouseButton: .left) else { interrupted = true; return false }
      drag.flags = .maskCommand
      drag.post(tap: .cghidEventTap)
    }
    try? await Task.sleep(for: .milliseconds(60))
    if Task.isCancelled || userTookOver() {
      placementLog.notice("Drag stopped before release: cancelled=\(Task.isCancelled) pointerTakenOver=\(userTookOver())")
      interrupted = true
    }
    return !interrupted
  }
}
