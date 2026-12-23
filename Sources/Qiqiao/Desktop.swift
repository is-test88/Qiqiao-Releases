import AppKit
import Observation
import OSLog
import UniformTypeIdentifiers

private let switchLog = Logger(subsystem: "io.github.is-test88.Qiqiao", category: "WindowActivation")

extension NSRunningApplication {
  @MainActor func requestVisibilityViaAccessibility(hidden: Bool, for row: Target) -> Bool {
    #if QIQIAO_STORE
      return false
    #else
      func matches() -> Bool {
        guard !Task.isCancelled, !isTerminated, processIdentifier == row.pid,
          let launch = row.launched, processStartDate == launch,
          (bundleIdentifier ?? "") == row.bundle,
          let live = NSRunningApplication(processIdentifier: row.pid), live.isEqual(self)
        else { return false }
        return true
      }
      // AppKit can decline cross-app visibility changes even for a regular app.
      // Use only existing AX access and leave confirmation to WindowReceipt.
      guard !AppEnvironment.sandboxed, AXIsProcessTrusted(), activationPolicy == .regular,
        row.pid != getpid(), matches() else { return false }
      let element = AXUIElementCreateApplication(row.pid)
      var settable = DarwinBoolean(false)
      let key = kAXHiddenAttribute as CFString
      guard AXUIElementSetMessagingTimeout(element, 0.2) == .success,
        AXUIElementIsAttributeSettable(element, key, &settable) == .success,
        settable.boolValue, matches() else { return false }
      return AXUIElementSetAttributeValue(element, key, hidden ? kCFBooleanTrue : kCFBooleanFalse) == .success
    #endif
  }

  // Launch Services may omit dates for Finder, standalone tools and menu extras. Keep the process incarnation
  // check both when enumerating and immediately before sending a press.
  var processStartDate: Date? {
    if let launchDate { return launchDate }
    #if QIQIAO_STORE
      return nil
    #else
      let pid = processIdentifier
      guard pid > 0, !isTerminated else { return nil }
      var info = proc_bsdinfo()
      let size = Int32(MemoryLayout<proc_bsdinfo>.size)
      guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
        info.pbi_pid == UInt32(pid), info.pbi_start_tvsec > 0, !isTerminated
      else { return nil }
      return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
    #endif
  }
}

struct Target: Identifiable, Sendable {
  let id = UUID()
  let pid: pid_t
  let name: String
  var detail: String
  let appOnly: Bool
  var bundle: String = ""
  var minimized = false
  var minimizedKnown = true
  var bounds: CGRect?
  var surfaces: [WindowSurface] = []
  var hidden = false
  var hasWindowTitle = true
  var launched: Date?
  var systemSymbol: String?
  var discovery: UInt64?
  var fullScreen: Bool?
  var placement: DesktopScope = .unknown
  var canPreview: Bool { canPreview(page: 0) }
  func canPreview(page: Int) -> Bool {
    guard !hidden, !minimized, pid > 0 else { return false }
    if !appOnly { return page == 0 }
    return surfaces.indices.contains(page) && surfaces[page].pid == pid
  }
}
// AXWindows can contain the application itself, stale entries or repeated handles.
// Preserve provider order and identify windows by handle, never by title.
enum WindowList {
  // Only retry a transient read, never a button press or attribute write.
  static func read<Element>(_ fetch: () -> (AXError, [Element]?)) -> [Element]? {
    guard !Task.isCancelled else { return nil }
    var (status, value) = fetch()
    if status == .cannotComplete && !Task.isCancelled { (status, value) = fetch() }
    return status == .success && !Task.isCancelled ? value : nil
  }

  static func validated<Element: Hashable>(
    _ candidates: [Element], root: Element, owner: pid_t,
    pid: (Element) -> pid_t?, role: (Element) -> String?
  ) -> [Element] {
    var seen = Set<Element>()
    return candidates.filter {
      !Task.isCancelled && owner > 0 && $0 != root && seen.insert($0).inserted
        && pid($0) == owner && role($0) == kAXWindowRole
    }
  }
}

extension WindowSurface {
  // AX can supply valid windows for one process and only an app for another.
  // Add preview pages to app rows without replacing AX handles or row IDs.
  static func attach(_ visible: [Self], to rows: [Target]) -> [Target] {
    let counts = Dictionary(grouping: visible, by: \.number)
    let grouped = Dictionary(grouping: visible.filter {
      $0.pid > 0 && $0.number != kCGNullWindowID && counts[$0.number]?.count == 1
        && !$0.bounds.isEmpty && !$0.bounds.isInfinite
    }, by: \.pid)
    return rows.map { input in
      guard input.appOnly else { return input }
      var row = input
      row.surfaces = grouped[row.pid] ?? []
      row.detail = row.surfaces.isEmpty ? "未检测到可见窗口" : "\(row.surfaces.count) 个可见窗口"
      return row
    }
  }
}

actor Desktop {
  var tabIndex: (UUID, WindowTabIndex<AXUIElement>)?
  private var handles: [UUID: AXUIElement] = [:]
  private var discovery = WindowDiscovery<AXUIElement>()
  private var discoverySession: UUID?

  func forgetDiscovery(_ session: UUID) {
    guard discoverySession == session else { return }
    discovery = .init()
    discoverySession = nil
  }

  private func rankWindows(_ rows: inout [Target], session: UUID, rules: CycleRules, missing: [pid_t: Date]) {
    if discoverySession != session {
      discoverySession = session
      discovery = .init()
    }
    var positions: [Int] = []
    var keys: [(pid_t, Date, AXUIElement)] = []
    for (index, row) in rows.enumerated() where !row.appOnly && rules.allows(row) {
      guard let launched = row.launched, let handle = handles[row.id] else { continue }
      positions.append(index)
      keys.append((row.pid, launched, handle))
    }
    for (index, batch) in zip(positions, discovery.observe(keys, missing: missing)) {
      rows[index].discovery = batch
    }
  }
  nonisolated func attribute(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, key as CFString, &value) == .success else { return nil }
    return value
  }
  func menuFrame(_ id: UUID) -> CGRect? {
    guard !Task.isCancelled, let element = handles[id] else { return nil }
    return bounds(element)
  }
  nonisolated private func bounds(_ element: AXUIElement) -> CGRect? {
    guard let point = attribute(element, kAXPositionAttribute),
      CFGetTypeID(point) == AXValueGetTypeID(), let size = attribute(element, kAXSizeAttribute),
      CFGetTypeID(size) == AXValueGetTypeID()
    else { return nil }
    var origin = CGPoint.zero
    var dimensions = CGSize.zero
    guard AXValueGetValue(point as! AXValue, .cgPoint, &origin),
      AXValueGetValue(size as! AXValue, .cgSize, &dimensions)
    else { return nil }
    return CGRect(origin: origin, size: dimensions)
  }
  private func windows(_ root: AXUIElement, owner: pid_t, requireComplete: Bool = false) -> [AXUIElement]? {
    guard AXUIElementSetMessagingTimeout(root, 0.12) == .success,
      let candidates: [AXUIElement] = WindowList.read({
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &value)
        return (status, value as? [AXUIElement])
      }) else { return nil }
    let valid = WindowList.validated(candidates, root: root, owner: owner, pid: { element in
      var pid: pid_t = 0
      return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }, role: { element in
      // Timeouts belong to individual AX objects, including equal handles.
      guard AXUIElementSetMessagingTimeout(element, 0.12) == .success else { return nil }
      return self.attribute(element, kAXRoleAttribute) as? String
    })
    // A nonempty reply consisting entirely of invalid roles is not evidence of closure.
    if !candidates.isEmpty && valid.isEmpty { return nil }
    return requireComplete && valid.count != candidates.count ? nil : valid
  }

  func activeWindow(_ row: Target) -> AXUIElement? {
    guard !AppEnvironment.sandboxed, !Task.isCancelled, !row.appOnly, let element = handles[row.id],
      let launch = row.launched, let app = NSRunningApplication(processIdentifier: row.pid),
      app.processStartDate == launch, !app.isTerminated, (app.bundleIdentifier ?? "") == row.bundle
    else { return nil }
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success, pid == row.pid,
      attribute(element, kAXRoleAttribute) as? String == kAXWindowRole
    else { return nil }
    return element
  }

  private func state(_ row: Target, _ key: String) -> Bool? {
    guard let element = activeWindow(row) else { return nil }
    return attribute(element, key) as? Bool
  }

  private func closed(_ row: Target) -> Bool? {
    // A missing window in one app's AX list can also mean it moved to another
    // Space. Require the original handle to be invalid as an independent signal.
    guard let element = handles[row.id], let launch = row.launched,
      let app = NSRunningApplication(processIdentifier: row.pid), !app.isTerminated,
      app.processStartDate == launch, (app.bundleIdentifier ?? "") == row.bundle
    else { return nil }
    var value: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value)
    guard result == .invalidUIElement else {
      return WindowChange.closureEvidence(role: result, listed: nil)
    }
    let owner = AXUIElementCreateApplication(row.pid)
    guard let windows = windows(owner, owner: row.pid, requireComplete: true) else { return nil }
    return WindowChange.closureEvidence(
      role: result, listed: windows.contains { CFEqual($0, element) })
  }

  private func pressClose(_ row: Target) -> Bool {
    guard row.hasWindowTitle, let window = activeWindow(row),
      let close = attribute(window, kAXCloseButtonAttribute),
      CFGetTypeID(close) == AXUIElementGetTypeID()
    else { return false }
    let button = close as! AXUIElement
    var pid: pid_t = 0
    guard AXUIElementGetPid(button, &pid) == .success, pid == row.pid,
      AXUIElementSetMessagingTimeout(button, 0.12) == .success,
      attribute(button, kAXRoleAttribute) as? String == kAXButtonRole,
      let parent = attribute(button, kAXWindowAttribute),
      CFGetTypeID(parent) == AXUIElementGetTypeID(), CFEqual(parent, window),
      attribute(button, kAXEnabledAttribute) as? Bool == true,
      let title = attribute(window, kAXTitleAttribute) as? String, !title.isEmpty,
      title == row.detail, !Task.isCancelled
    else { return false }
    return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
  }

  func change(_ action: WindowAction, row: Target, input: WindowInput? = nil) async -> WindowChange {
    guard !AppEnvironment.sandboxed, AXIsProcessTrusted(), activeWindow(row) != nil
    else { return .unavailable }
    if action == .close {
      return await WindowChange.perform(
        initial: false, desired: true,
        request: { self.pressClose(row) }, read: { self.closed(row) })
    }
    let key: String
    switch action {
    case .minimize, .restore: key = kAXMinimizedAttribute
    case .fullScreen: key = "AXFullScreen"
    default: return .unavailable
    }
    guard let current = state(row, key) else { return .unavailable }
    // A menu labelled “enter” must never exit if the state changed while open.
    let desired = WindowChange.desired(action, displayed: row.fullScreen, current: current)
    return await WindowChange.perform(
      initial: current, desired: desired,
      request: {
        guard let element = self.activeWindow(row), !Task.isCancelled, input?.current != false else { return false }
        return AXUIElementSetAttributeValue(
          element, key as CFString, desired ? kCFBooleanTrue : kCFBooleanFalse) == .success
      }, read: { input?.current == false ? nil : self.state(row, key) },
      retryMissing: { (action == .minimize || action == .restore) && input?.current != false })
  }
  func attachVisibleWindows(_ rows: [Target]) -> [Target] {
    guard !Task.isCancelled else { return [] }
    let owners = Set(rows.lazy.filter { $0.appOnly && $0.pid > 0 }.map(\.pid))
    guard !owners.isEmpty else { return rows }
    let visible = WindowSurface.visible(owners: owners)
    guard !Task.isCancelled else { return [] }
    return WindowSurface.attach(visible, to: rows)
  }

  func place(_ rows: [Target]) -> [Target] {
    guard !Task.isCancelled, !rows.isEmpty else { return [] }
    let snapshot = DesktopSnapshot.capture(owners: Set(rows.map(\.pid)))
    guard !Task.isCancelled else { return [] }
    return snapshot.annotate(rows)
  }

  // macOS 27 hosts other apps' buttons alongside system controls. Only accept
  // identified Apple extras here. Never infer the owner from position or title.
  nonisolated private func visibleControl(_ element: AXUIElement, pid: pid_t) -> Bool {
    guard let frame = bounds(element), BarSystemItem.validFrame(frame),
      attribute(element, "AXHidden") as? Bool != true else { return false }
    return visibleControl(element, pid: pid, frame: frame)
  }

  nonisolated private func visibleControl(_ element: AXUIElement, pid: pid_t, frame: CGRect) -> Bool {
    var hit: AXUIElement?
    var owner: pid_t = 0
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),
        Float(frame.midX), Float(frame.midY), &hit) == .success, let hit,
      AXUIElementGetPid(hit, &owner) == .success, owner == pid else { return false }
    if CFEqual(hit, element) { return true }
    if let id = attribute(element, kAXIdentifierAttribute) as? String, !id.isEmpty,
      let actual = attribute(hit, kAXIdentifierAttribute) as? String, !actual.isEmpty {
      return id == actual
    }
    guard let actual = bounds(hit) else { return false }
    return abs(actual.midX - frame.midX) < 3 && abs(actual.midY - frame.midY) < 4
  }

  private func systemControls(_ root: AXUIElement, pid: pid_t, extras: [AXUIElement]) -> [(AXUIElement, BarSystemItem)] {
    let windows = attribute(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
    var seen = Set<String>()
    var output: [(AXUIElement, BarSystemItem)] = []
    func collect(_ element: AXUIElement, depth: Int) {
      guard !Task.isCancelled else { return }
      let id = attribute(element, kAXIdentifierAttribute) as? String ?? ""
      if id.lowercased().hasPrefix("com.apple.menuextra.") {
        guard let item = BarSystemItem.resolve(id, description: attribute(element, kAXDescriptionAttribute) as? String ?? ""),
          visibleControl(element, pid: pid), seen.insert(id.lowercased()).inserted else { return }
        output.append((element, item))
      } else if depth > 0 {
        let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        for child in children.prefix(128) { collect(child, depth: depth - 1) }
      }
    }
    let roots = windows.isEmpty ? attribute(root, kAXChildrenAttribute) as? [AXUIElement] ?? [] : windows
    for window in roots.prefix(32) { collect(window, depth: 2) }
    for extra in extras { collect(extra, depth: 1) }
    return output
  }

  func scan(_ apps: [Target], bar: Bool, geometry: Bool = false, actions: Bool = false,
            chronology: (UUID, CycleRules)? = nil) -> [Target] {
    var result: [Target] = []
    var missing: [pid_t: Date] = [:]
    tabIndex = nil
    handles.removeAll()
    // Recheck on the actor. Permission may change after the catalog scheduled
    // this scan. App-only rows are supplied separately by the catalog.
    guard !AppEnvironment.sandboxed, !Task.isCancelled, AXIsProcessTrusted() else { return [] }
    for app in apps {
      if Task.isCancelled { break }
      let root = AXUIElementCreateApplication(app.pid)
      let elements: [AXUIElement]
      if bar {
        guard app.launched != nil, AXUIElementSetMessagingTimeout(root, 0.12) == .success else { continue }
        if let extras = attribute(root, "AXExtrasMenuBar"), CFGetTypeID(extras) == AXUIElementGetTypeID() {
          elements = attribute(extras as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] ?? []
        } else { elements = [] }
        if app.bundle.lowercased() == "com.apple.menubaragent" {
          for (control, item) in systemControls(root, pid: app.pid, extras: elements) {
            let row = Target(pid: app.pid, name: item.title, detail: "系统菜单栏", appOnly: false,
              bundle: app.bundle, bounds: bounds(control), launched: app.launched, systemSymbol: item.symbol)
            handles[row.id] = control
            result.append(row)
          }
          continue
        }
      } else {
        let reply = app.launched == nil ? nil : windows(root, owner: app.pid)
        if reply == nil, let launch = app.launched, let (_, rules) = chronology,
          !rules.items.contains(where: {
            !$0.pause && ($0.bundle.isEmpty || $0.bundle.caseInsensitiveCompare(app.bundle) == .orderedSame)
          }) {
          missing[app.pid] = launch
        }
        elements = reply ?? []
        if elements.isEmpty { result.append(app) }
      }
      for (index, e) in elements.enumerated() {
        if bar && app.bundle.lowercased().hasPrefix("com.apple.") && !visibleControl(e, pid: app.pid) { continue }
        let title = attribute(e, bar ? kAXDescriptionAttribute : kAXTitleAttribute) as? String ?? ""
        let minimized = bar ? nil : attribute(e, kAXMinimizedAttribute) as? Bool
        let inputMenu = bar && app.bundle.lowercased() == "com.apple.textinputmenuagent"
        let row = Target(
          pid: app.pid, name: inputMenu ? "输入法" : app.name,
          detail: inputMenu ? "系统菜单栏" : title.isEmpty ? (bar ? "图标 " : "窗口 ") + String(index + 1) : title, appOnly: false,
          bundle: app.bundle,
          minimized: minimized == true, minimizedKnown: minimized != nil,
          bounds: (geometry || bar) ? bounds(e) : nil, hidden: app.hidden, hasWindowTitle: !bar && !title.isEmpty,
          launched: app.launched, systemSymbol: inputMenu ? "keyboard" : nil,
          fullScreen: actions && !bar ? attribute(e, "AXFullScreen") as? Bool : nil)
        handles[row.id] = e
        result.append(row)
      }
    }
    if !bar, !Task.isCancelled, let (session, rules) = chronology {
      rankWindows(&result, session: session, rules: rules, missing: missing)
    }
    return result
  }
  func identity(of row: Target) -> WindowIdentity? {
    guard let element = activeWindow(row), AXIsProcessTrusted(),
      let title = attribute(element, kAXTitleAttribute) as? String, title == row.detail,
      !title.isEmpty,
      let position = attribute(element, kAXPositionAttribute),
      CFGetTypeID(position) == AXValueGetTypeID(),
      let size = attribute(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID()
    else { return nil }
    var point = CGPoint.zero
    var dimensions = CGSize.zero
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success, pid == row.pid,
      AXValueGetValue(position as! AXValue, .cgPoint, &point),
      AXValueGetValue(size as! AXValue, .cgSize, &dimensions)
    else { return nil }
    return WindowIdentity(pid: pid, title: title, frame: CGRect(origin: point, size: dimensions))
  }
  private func focusedWindow(_ row: Target) -> AXUIElement? {
    guard !AppEnvironment.sandboxed, AXIsProcessTrusted(), let window = activeWindow(row)
    else { return nil }
    let root = AXUIElementCreateApplication(row.pid)
    AXUIElementSetMessagingTimeout(root, 0.08)
    guard let focused = attribute(root, kAXFocusedWindowAttribute),
      CFGetTypeID(focused) == AXUIElementGetTypeID(), CFEqual(focused, window)
    else { return nil }
    return window
  }

  func isFocused(_ row: Target) -> Bool { focusedWindow(row) != nil }

  func focusedFrame(_ row: Target) -> CGRect? {
    guard let window = focusedWindow(row) else { return nil }
    return bounds(window)
  }

  func perform(_ row: Target, bar: Bool, input: WindowInput?) async -> Bool {
    guard !AppEnvironment.sandboxed, !Task.isCancelled, AXIsProcessTrusted(),
      let element = bar ? handles[row.id] : activeWindow(row)
    else { return false }
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success, pid == row.pid else { return false }
    if bar {
      guard let launched = row.launched, let app = NSRunningApplication(processIdentifier: pid),
        !app.isTerminated, app.processStartDate == launched, (app.bundleIdentifier ?? "") == row.bundle
      else { return false }
      guard !Task.isCancelled else { return false }
      return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }
    guard let input, input.current else { return false }
    let minimized = attribute(element, kAXMinimizedAttribute) as? Bool
    if minimized == nil && row.minimized { return false }
    var result = WindowChange.already
    if minimized == true {
      result = await change(.restore, row: row, input: input)
      guard let live = activeWindow(row), CFEqual(element, live) else { return false }
    }
    guard input.permitsContinuation(after: result) else { return false }
    return AXUIElementPerformAction(element, kAXRaiseAction as CFString) == .success
  }
}
@MainActor @Observable final class Catalog {
  let barAnchor = Target(pid: getpid(), name: "七巧", detail: "菜单栏入口", appOnly: false,
    bundle: BarRules.ownerBundle,
    launched: NSRunningApplication.current.processStartDate)
  var collectionPlan: BarCollectPlan?
  let nameIndex = TargetNameIndex()
  var rows: [Target] = [] {
    didSet { nameIndex.reset() }
  }
  var section: BarSection = .ordinary {
    didSet { cancelBarNavigation() }
  }
  // A search edit, including the clear button, supersedes an outstanding page request.
  var barQuery = "" {
    didSet { if oldValue != barQuery { cancelBarNavigation() } }
  }
  private var pendingNavigation: (() -> Void)?
  func cancelBarNavigation() { pendingNavigation = nil }
  func navigateBar(to destination: BarSection?, unavailable: @escaping () -> Void) {
    cancelBarNavigation()
    guard isBar, !barStorage.blocksList else { return }
    if openBarPage(destination) { return }
    if destination == nil, section == .privateItems {
      // Even with no public results, never carry a private query into a public group.
      section = rules.initialSection
      barQuery = ""
    }
    guard loading else { unavailable(); return }
    pendingNavigation = { [weak self] in
      guard let self, self.isBar, !self.barStorage.blocksList else { return }
      let changed = self.openBarPage(destination)
      if changed || !self.loading {
        self.cancelBarNavigation()
        if !changed { unavailable() }
      }
    }
  }
  private func openBarPage(_ destination: BarSection?) -> Bool {
    let original = section
    let opened = destination.map { chooseBarSection($0) } ?? cycleBarSection()
    if opened && section != original { barQuery = "" }
    return opened
  }
  var rules = BarRules()
  private var importedRules = BarRules()
  private var recovery = BarRecovery()
  let groupIcons = BarGroupIcons()
  let arrangementGlyphs = BarGlyphCache()
  private(set) var pendingArrangement: [Target] = []

  private func prepareArrangement(_ running: [Target]) {
    rows = recovery.pending(rules: rules, running: running)
    pendingArrangement = recovery.arrangement(rows)
  }
  private(set) var retrying = false
  var groupUnavailable: Bool { isBar && trusted && recovery.missing.contains(section) }
  func applyRules(_ value: BarRules) {
    // A group edit can make a previously public name or search private.
    if importedRules.hidden != value.hidden { clearBarRecents() }
    importedRules = value
    recovery = BarRecovery()
    section = value.initialSection
  }
  let barStorage: BarRetention
  init(barStorage: BarRetention = BarRetention()) { self.barStorage = barStorage }
  @ObservationIgnored var barLayoutChanged: (() -> Void)?
  var barLibrary = BarLibrary() {
    didSet {
      if oldValue.revision != barLibrary.revision {
        barStorage.edited(barLibrary.layouts)
        barLayoutChanged?()
      }
    }
  }
  func installLayouts(_ layouts: BarProfiles) {
    barLibrary = BarLibrary(layouts: layouts)
    clearBarRecents()
    barQuery = ""
    applyRules(layouts.selected?.rules ?? BarRules())
    if isBar { refresh(bar: true) }
  }
  var barSearchFocus: UUID?
  private(set) var barRecents = BarRecents()
  var lastSection: BarSection {
    guard rules.hasRules else { return .always }
    if let owner = barRecents.queryBundle { return rules.section(owner) }
    return barRecents.querySection
  }
  func restoreBarQuery(_ expected: BarRecents, revision: Int) -> String? {
    guard isBar, !barStorage.blocksList, revision == recentRevision, expected == barRecents,
      !expected.lastQuery.isEmpty, lastSection != .privateItems else { return nil }
    section = lastSection
    barSearchFocus = UUID()
    return expected.lastQuery
  }
  private(set) var recentRevision = 0
  func clearBarRecents() {
    recentRevision &+= 1
    barRecents.clear()
  }
  func rememberBar(_ row: Target, query: String, section: BarSection, revision: Int) {
    guard revision == recentRevision, section != .privateItems,
      importedRules.section(row.bundle) != .privateItems else { return }
    barRecents.record(row, query: query, section: section)
  }
  // Keep unmatched rules editable without counting them as current status items.
  // Offline rows preserve a saved position for the next launch. They are
  // never chips, including during the first scan and the recovery retry.
  var arrangementRows: [Target] {
    guard isBar else { return [] }
    let pending = loading && trusted && !pendingArrangement.isEmpty
    return (pending ? pendingArrangement : rows).filter { row in
      guard row.pid > 0, !row.bundle.isEmpty else { return false }
      if pending { return true }
      return row.appOnly ? rules.contains(row.bundle) : trusted
    }
  }

  var listedBarRows: [Target] {
    guard isBar else { return [] }
    return rows.filter { row in
      row.pid > 0 && !row.bundle.isEmpty && (trusted ? !row.appOnly : rules.contains(row.bundle))
    }
  }

  var unavailableBarRules: [Target] {
    guard isBar, !loading else { return [] }
    return rows.filter {
      $0.appOnly && ($0.pid == 0 || trusted) && rules.contains($0.bundle) && rules.section($0.bundle) == section
    }
  }
  var choosingBarFile = false
  private var pendingAction: Task<Void, Never>?
  private(set) var actionTarget: UUID?
  private var actionID = UUID()
  private(set) var isBar = false
  var filters = WindowFilter()
  func filtered(_ filter: String) -> [Target] {
    let candidates = (isBar ? listedBarRows : rows).filter {
      (!isBar || rules.section($0.bundle) == section)
        && $0.matches(filter, index: nameIndex)
    }
    guard !isBar else { return candidates }
    return filters.apply(candidates, screen: filters.screenFrame())
  }
  func action(_ operation: WindowAction, row: Target, model: Model) {
    guard actionTarget == nil else { model.say("正在核对上一项操作"); return }
    guard !isBar, rows.contains(where: { $0.id == row.id }), let launch = row.launched,
      let app = NSRunningApplication(processIdentifier: row.pid), !app.isTerminated,
      app.processStartDate == launch, (app.bundleIdentifier ?? "") == row.bundle
    else {
      model.say("目标已变化，请刷新")
      return
    }
    pendingAction?.cancel()
    let token = UUID()
    actionID = token
    actionTarget = row.id
    pendingAction = Task {
      defer { if token == actionID { actionTarget = nil } }
      guard !Task.isCancelled, model.tab == .windows, !isBar,
        rows.contains(where: { $0.id == row.id })
      else { return }
      let message: String
      switch operation {
      case .quit:
        #if QIQIAO_STORE
        message = "请切到目标应用，确认后按 ⌘Q"
        #else
        guard !AppEnvironment.sandboxed else {
          model.say("请切到目标应用，确认后按 ⌘Q")
          return
        }
        message = await ApplicationQuit.perform(row)
        #endif
      case .hide, .unhide:
        let result = await WindowReceipt.perform(
          hidden: operation == .hide,
          current: {
            guard !app.isTerminated, let live = NSRunningApplication(processIdentifier: row.pid),
              live.isEqual(app), live.processStartDate == launch, (live.bundleIdentifier ?? "") == row.bundle
            else { return nil }
            return live.isHidden
          }, request: { operation == .hide ? app.hide() : app.unhide() },
          fallback: { app.requestVisibilityViaAccessibility(hidden: operation == .hide, for: row) })
        message = result.message(hidden: operation == .hide)
      default:
        let result = await desktop.change(operation, row: row)
        message = result.message(operation)
      }
      guard !Task.isCancelled, model.tab == .windows, !isBar else { return }
      model.say(message)
      do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
      if model.tab == .windows && !isBar {
        pendingAction = nil
        refresh(bar: false)
      }
    }
  }
  var access: DesktopAccess = .needsPermission
  var trusted: Bool { access == .controls }
  var loadingPlaceholder: String {
    if loading { return "正在查找…" }
    if isBar && !rules.hasRules {
      switch access {
      case .sandbox: return "还没有可用的图标分组"
      case .needsPermission: return "允许辅助功能后刷新，识别菜单栏图标"
      case .controls: return "暂未找到可点按的图标"
      }
    }
    if !isBar {
      if filters.desktopScope != .all {
        return "没有符合「" + filters.desktopScope.label + "」的结果，试试全部桌面"
      }
      if filters.windowScope != .all { return "没有匹配的窗口，试试全部状态" }
      return filters.screenOnly ? "此屏幕未找到匹配窗口，试试所有屏幕" : "没有符合当前筛选条件的应用"
    }
    return "此分组暂无可用项目"
  }
  var loading = false
  let desktop = Desktop()
  let tabs = WindowTabs()
  private var job: Task<Void, Never>?
  let preview = WindowPreview()
  func previewWindow(_ row: Target, page: Int = 0) {
    guard !isBar, row.canPreview(page: page),
      let current = rows.first(where: { $0.id == row.id }),
      !row.appOnly || current.surfaces.contains(row.surfaces[page])
    else { return }
    if PreviewDisplays.pausedNow {
      preview.show(row, page: page) { throw PreviewError.displayPaused }
      return
    }
    let allowed = CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
    guard rows.contains(where: { $0.id == row.id }) else { return }
    preview.show(row, page: page) { [desktop] in
      guard allowed else { throw PreviewError.permission }
      if row.appOnly { return try await row.surfaces[page].thumbnail(bundle: row.bundle) }
      return try await desktop.thumbnail(for: row)
    }
  }
  func refreshBarAccessIfNeeded() {
    guard isBar, access != Self.currentAccess() else { return }
    refresh(bar: true)
  }

  private static func currentAccess() -> DesktopAccess {
    DesktopAccess.resolve(sandboxed: AppEnvironment.sandboxed, authorized: AXIsProcessTrusted())
  }
  static func running(_ bar: Bool) -> [Target] {
    NSWorkspace.shared.runningApplications.filter {
      !$0.isTerminated && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        && ($0.activationPolicy == .regular || (bar && $0.activationPolicy == .accessory))
    }.map {
      Target(
        pid: $0.processIdentifier, name: $0.localizedName ?? "应用", detail: "打开应用",
        appOnly: true, bundle: $0.bundleIdentifier ?? "", hidden: $0.isHidden, launched: $0.processStartDate)
    }
  }
  @ObservationIgnored private var timeSession: UUID?
  func stopTimeOrder() {
    guard let session = timeSession else { return }
    timeSession = nil
    Task { [desktop] in await desktop.forgetDiscovery(session) }
  }

  func refresh(bar: Bool, applicationsOnly: Bool = false, timeRules: CycleRules? = nil,
               snapshot: [[String: Any]]? = nil) {
    #if PREVIEW_FIXTURES
      // Exercise the real sidebar buttons without enumerating other applications or windows.
      if CommandLine.arguments.contains("--snapshot") && CommandLine.arguments.contains("--workspace-roundtrip") {
        clear()
        isBar = bar
        access = .sandbox
        rows = [Target(pid: getpid(), name: "示例应用", detail: "导航样本", appOnly: true)]
        return
      }
    #endif
    pendingAction?.cancel()
    if bar {
      let scanner = desktop
      refreshBar(apps: { Self.running(true) }, authorization: Self.currentAccess) { apps in
        await scanner.scan(apps, bar: true)
      }
      return
    }
    clearPending()
    cancelBarNavigation()
    barQuery = ""
    isBar = false
    rules = BarRules()
    access = Self.currentAccess()
    let apps = Self.running(false)
    if timeRules == nil || applicationsOnly || !trusted { stopTimeOrder() }
    guard trusted && !applicationsOnly else {
      showApplications(apps, snapshot: snapshot)
      return
    }
    rows = []
    loading = true
    let chronology = timeRules.map { rules in
      let session = timeSession ?? UUID()
      timeSession = session
      return (session, rules)
    }
    let checkPlacement = filters.desktopScope != .all
    job = Task {
      let scanned = await desktop.scan(apps, bar: false,
        geometry: checkPlacement || filters.screenOnly, actions: true, chronology: chronology)
      let result = checkPlacement ? await desktop.place(scanned) : await desktop.attachVisibleWindows(scanned)
      guard !Task.isCancelled else { return }
      finishWindowScan(result, authorization: Self.currentAccess(), applications: { Self.running(false) })
    }
  }

  private func showApplications(_ apps: [Target], snapshot: [[String: Any]]? = nil) {
    filters.windowScope = .all
    let scope = filters.desktopScope
    if scope == .all {
      // Quick release must be able to select an application synchronously.
      let surfaces = WindowSurface.visible(owners: Set(apps.map(\.pid)), snapshot: snapshot)
      rows = DesktopAccess.applications(apps, windows: surfaces)
      loading = false
      return
    }
    if scope != .onScreen { filters.display = .all }
    rows = []
    loading = true
    job = Task {
      let result = await desktop.place(apps)
      guard !Task.isCancelled else { return }
      rows = result
      loading = false
    }
  }

  func finishWindowScan(_ result: [Target], authorization: DesktopAccess, applications: () -> [Target]) {
    access = authorization
    if trusted {
      rows = result
    } else {
      stopTimeOrder()
      showApplications(applications())
      return
    }
    loading = false
  }

  private func clearPending() {
    tabs.clear()
    preview.clear()
    job?.cancel()
    job = nil
    pendingArrangement = []
    loading = false
    retrying = false
  }
  func refreshBar(
    apps: @escaping @MainActor () -> [Target],
    authorization: @escaping @MainActor () -> DesktopAccess,
    retryDelay: Duration = .milliseconds(900),
    scan: @escaping @MainActor ([Target]) async -> [Target]
  ) {
    clearPending()
    if !isBar { section = importedRules.initialSection }
    isBar = true
    rules = importedRules
    func allowed(_ running: [Target]) -> Bool {
      access = authorization()
      guard trusted else {
        arrangementGlyphs.clear()
        recovery = BarRecovery()
        // Never manufacture icon actions when AX cannot supply a live element.
        let available = WindowFilter.applications(in: running.filter { rules.contains($0.bundle) }).map {
          Target(pid: $0.pid, name: $0.name, detail: "已保存的分组规则", appOnly: true, bundle: $0.bundle, launched: $0.launched)
        }
        rows = rules.merge(live: available, running: running)
        pendingNavigation?()
        return false
      }
      return true
    }
    let initial = apps()
    guard allowed(initial) else { return }
    prepareArrangement(initial)
    loading = true
    job = Task {
      defer {
        if !Task.isCancelled {
          loading = false
          retrying = false
          job = nil
          pendingNavigation?()
        }
      }
      var current = initial
      for attempt in 0...1 {
        guard !Task.isCancelled else { return }
        let live = await scan(current)
        guard !Task.isCancelled else { return }
        current = apps()
        guard allowed(current) else { return }
        pendingArrangement = []
        rows = recovery.finish(rules: rules, live: live, running: current)
        pendingNavigation?()
        guard attempt == 0,
          recovery.reserveRetry(at: .seconds(ProcessInfo.processInfo.systemUptime))
        else { return }
        retrying = true
        do { try await Task.sleep(for: retryDelay) } catch { return }
        guard !Task.isCancelled else { return }
        current = apps()
        guard allowed(current) else { return }
        prepareArrangement(current)
      }
    }
  }
  func waitForRefresh() async { await job?.value }
  func clear() {
    collectionPlan = nil
    pendingAction?.cancel()
    pendingAction = nil
    actionTarget = nil
    actionID = UUID()
    clearPending()
    isBar = false
    barQuery = ""
    barSearchFocus = nil
    filters = WindowFilter()
    section = .ordinary
    rules = BarRules()
    rows = []
  }
  func open(
    _ target: Target, bar: Bool, model: Model, application: Bool = false, query: String = "",
    windowInput: WindowInput? = nil
  ) {
    guard bar == isBar, rows.contains(where: { $0.id == target.id }) else {
      model.say("列表已更新，请重新选择")
      return
    }
    guard target.pid > 0, let app = NSRunningApplication(processIdentifier: target.pid),
      !app.isTerminated, (app.bundleIdentifier ?? "") == target.bundle,
      target.launched == nil || target.launched == app.processStartDate
    else {
      model.say("应用已退出，请刷新")
      return
    }
    let revision = recentRevision
    let group = rules.section(target.bundle)
    let input = bar ? nil : (windowInput ?? WindowInput())
    guard input?.current != false else { return }
    let pointer = CyclePointer.begin(bar: bar)
    let selection = CyclePointer.revision

    let initial = bar ? nil : NSWorkspace.shared.frontmostApplication?.processIdentifier
    let operation = Task {
      @MainActor func valid() -> Bool {
        !Task.isCancelled && selection == CyclePointer.revision && input?.current == true
          && !app.isTerminated && (target.launched == nil || app.processStartDate == target.launched)
      }
      if !bar || target.appOnly || application {
        if bar {
          guard WindowActivation.activateApplication(app, appOnly: true) else {
            model.select(.bar)
            model.reveal()
            model.say("无法打开该应用")
            return
          }
        } else {
          let appOnlySwitch = target.appOnly || application
          let hasVisible = !WindowSurface.visible(owners: [target.pid]).isEmpty
          let needsForceRequest = app.isHidden
            || (WindowActivation.shouldReopen(
              appOnly: appOnlySwitch, hidden: app.isHidden, visibleWindows: hasVisible,
              regularPolicy: app.activationPolicy == .regular) && app.bundleURL != nil)
          let arrived = await WindowActivation.resolve(
            initial: initial, target: target.pid, current: valid,
            front: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
            forceRequest: needsForceRequest,
            request: {
              WindowActivation.activateApplication(
                app, appOnly: appOnlySwitch, hasVisibleWindows: hasVisible)
            },
            fallback: {
              #if QIQIAO_STORE
                return false
              #else
                guard !AppEnvironment.sandboxed, AXIsProcessTrusted(), valid(),
                  app.activationPolicy == .regular, target.launched != nil,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == initial
                else { return false }
                let root = AXUIElementCreateApplication(target.pid)
                AXUIElementSetMessagingTimeout(root, 0.15)
                switchLog.info("Retry foreground activation")
                return AXUIElementSetAttributeValue(root, kAXFrontmostAttribute as CFString, kCFBooleanTrue) == .success
              #endif
            })
          guard arrived, valid() else {
            switchLog.info("Activation interrupted or unavailable")
            if valid(), NSWorkspace.shared.frontmostApplication?.processIdentifier == initial {
              model.say("未切换应用，请重试")
            }
            return
          }
        }
        if target.appOnly || application {
          if bar { rememberBar(target, query: query, section: group, revision: revision) }
          else { await pointer?.follow(target, application: true, desktop: desktop) }
          return
        }
      }
      let accepted = await desktop.perform(target, bar: bar, input: input)
      guard bar || (selection == CyclePointer.revision && input?.current == true) else { return }
      if !accepted {
        model.select(bar ? .bar : .windows)
        model.reveal()
        model.say(bar ? "无法点按图标，可打开应用" : "未能定位窗口，请刷新")
      } else if bar {
        rememberBar(target, query: query, section: group, revision: revision)
      } else {
        let receipt = await WindowFocusReceipt.verify(
          current: { selection == CyclePointer.revision && input?.current == true },
          frontmost: {
            app.isActive && !app.isTerminated && app.processStartDate == target.launched
              && NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid
          },
          focused: { await self.desktop.isFocused(target) })
        guard selection == CyclePointer.revision, input?.current == true else { return }
        switch receipt {
        case .confirmed:
          await pointer?.follow(target, application: false, desktop: desktop)
        case .activationTimedOut:
          guard WindowFocusReceipt.canPresentTimeout(
            initial: initial, target: target.pid,
            front: NSWorkspace.shared.frontmostApplication?.processIdentifier)
          else { return }
          model.select(.windows)
          model.reveal()
          model.say("如果没有切到目标应用，请重新选择")
        case .unconfirmed:
          model.select(.windows)
          model.reveal()
          model.say("已打开应用。若窗口不对，请重新选择")
        case .superseded: break
        }
      }
    }
    if !bar { CyclePointer.track(operation, selection: selection) }
  }
}

@MainActor @Observable final class Wheel {
  private var port: CFMachPort?
  private var source: CFRunLoopSource?
  var enabled: Bool { port != nil }
  private(set) var waitingForMouseTool = false
  private(set) var waitingButtonsForMouseTool = false
  var enhancementRequested: Bool { waitingForMouseTool || (enabled && trial.remaining == 0) }
  @ObservationIgnored private var lastTapTimeout: ContinuousClock.Instant?
  private(set) var recovery: String?
  private let canPost: () -> Bool
  private let conflictingMouseTool: () -> Bool
  struct Foreground: Equatable {
    let pid: pid_t
    let id: String?
    @MainActor static func current() -> Self? {
      guard let app = NSWorkspace.shared.frontmostApplication, !app.isTerminated else { return nil }
      return Self(pid: app.processIdentifier, id: app.bundleIdentifier)
    }
  }
  private let foreground: () -> Foreground?
  private let destination: () -> WheelDestination?
  private var motionProfile: WheelProfile?
  private var motionApp: Foreground?
  var pendingMotion: Bool { buffer.active }
  let buttons = MouseButtons()
  var editingDevices = false
  var deviceProfiles: [String: WheelProfile] = [:] {
    didSet { resetMotion(); saveEditedPreset(); matcher.replace(connectedDevices) }
  }
  private(set) var connectedDevices: [WheelDevice] = []
  private(set) var deviceStatus = "扫描后可为不同型号的鼠标设置滚轮"
  private(set) var lastWheelDevice: String?
  private(set) var lastFeedback: WheelFeedback?
  private func report(_ result: WheelFeedback) {
    if lastFeedback != result { lastFeedback = result }
  }
  private(set) var motionDevice: UInt64?
  @ObservationIgnored private let monitor = WheelDeviceMonitor()
  @ObservationIgnored private var matcher = WheelDeviceMatcher()
  var editingRules = false
  var editingPreset = false
  var presetStore: WheelPresetStore?
  var savedPreset: WheelPreset?
  var damagedPreset = false
  var presetMessage = ""
  @ObservationIgnored var autosavePreset = false
  var resumeOnLaunch = false
  var resumeDefaults: UserDefaults?
  var ruleNames: [String: String] = [:]
  let trial = WheelTrial()
  var rules = WheelRules() { didSet { resetMotion(); saveEditedPreset() } }
  var profile: WheelProfile {
    WheelProfile(vertical: vertical, horizontal: horizontal, smoothY: smoothY, smoothX: smoothX,
                 feel: feel, tuning: tuning)
  }
  func foregroundChanged() {
    buttons.foregroundChanged()
    resetMotion()
    trial.cancel()
  }
  init(canPost: @escaping () -> Bool = { CGPreflightPostEventAccess() },
       conflictingMouseTool: @escaping () -> Bool = { InputConflict.mouse.isRunning },
       foreground: @escaping () -> Foreground? = { Foreground.current() },
       destination: @escaping () -> WheelDestination? = { WheelDestination.current() }) {
    self.foreground = foreground
    self.destination = destination
    self.canPost = canPost
    self.conflictingMouseTool = conflictingMouseTool
  }
  private func checkOutput(_ required: Bool) -> Bool {
    guard required else { return true }
    guard canPost() else {
      restore("无法发送平滑滚动，请检查权限或关闭全局及应用规则中的平滑和切换平滑键")
      return false
    }
    return true
  }
  private func restore(_ reason: String) {
    stop()
    recovery = reason + " · 已恢复系统滚动"
  }
  func suspendForSessionChange() {
    closeDevices()
    if (enabled || waitingForMouseTool) && !deviceProfiles.isEmpty {
      restore("按设备设置的滚轮已暂停，请重新试滚")
    }
    #if !QIQIAO_STORE
    buttons.tools.stop()
    #endif
    if buttons.enabled { buttons.stop("按键映射已暂停，请重新开启") }
  }
  func yieldToMouseTool() {
    if enabled {
      let shouldResume = trial.remaining == 0 && resumeOnLaunch
      restore("其他鼠标增强工具已启动")
      waitingForMouseTool = shouldResume
    }
    if buttons.enabled {
      waitingButtonsForMouseTool = true
      buttons.stop("其他鼠标增强工具已启动，已恢复系统按键")
    }
  }
  // Only a conflict suspends a retained setting. A disabled switch, failed
  // permission check or temporary trial must never arm an automatic restart.
  func reconcileMouseTool() {
    if conflictingMouseTool() {
      yieldToMouseTool()
    } else {
      if waitingForMouseTool {
        waitingForMouseTool = false
        recovery = "未恢复滚轮增强，请检查权限和设置后重新开启"
        resumeAfterConflict()
      }
      if waitingButtonsForMouseTool {
        waitingButtonsForMouseTool = false
        buttons.start()
      }
    }
  }

  private func tapInterrupted(_ type: CGEventType) {
    // The system disables main-loop taps during a stall. Drop stale motion
    // and retry once, never overriding a user-requested disable.
    if type == .tapDisabledByTimeout, let port, CFMachPortIsValid(port),
      lastTapTimeout.map({ $0.duration(to: .now) >= .seconds(10) }) ?? true {
      lastTapTimeout = .now
      resetMotion()
      CGEvent.tapEnable(tap: port, enable: true)
      if CGEvent.tapIsEnabled(tap: port) { return }
    }
    restore("系统已中断滚轮处理")
  }

  var vertical = true { didSet { resetMotion(); saveEditedPreset() } }
  var horizontal = false { didSet { resetMotion(); saveEditedPreset() } }
  var smoothY = false { didSet { resetMotion(); saveEditedPreset() } }
  var smoothX = false { didSet { resetMotion(); saveEditedPreset() } }
  var feel = WheelFeel.standard { didSet { resetMotion(); saveEditedPreset() } }
  var tuning = WheelTuning() { didSet { resetMotion(); saveEditedPreset() } }
  private var buffer = WheelBuffer()
  private var motionFlags: CGEventFlags = []
  private var pulse: CADisplayLink?
  private var pulseFrame = CGRect.null
  private var motionClock = WheelClock()

  func displaysChanged() {
    if pulse != nil { resetMotion() }
  }

  private func followDisplay() -> Bool {
    if pulse != nil && pulseFrame.isInfinite { return true }
    let point = NSEvent.mouseLocation
    if pulse != nil && pulseFrame.contains(point) { return true }
    let screens = NSScreen.screens
    guard let screen = screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
    else { resetMotion(); return false }
    pulse?.invalidate()
    let receiver = FrameTarget()
    receiver.wheel = self
    let link = screen.displayLink(target: receiver, selector: #selector(FrameTarget.frame(_:)))
    pulseFrame = screens.count == 1 ? .infinite : screen.frame
    pulse = link
    link.add(to: .main, forMode: .common)
    return true
  }

  @MainActor private final class FrameTarget: NSObject {
    weak var wheel: Wheel?
    @objc func frame(_ sender: CADisplayLink) {
      guard let wheel, wheel.enabled, wheel.pulse === sender else {
        sender.invalidate()
        return
      }
      wheel.tick()
    }
  }
  var matchNotches = UserDefaults.standard.object(forKey: "wheel.matchNotches") as? Bool ?? true {
    didSet {
      resetMotion()
      UserDefaults.standard.set(matchNotches, forKey: "wheel.matchNotches")
    }
  }
  nonisolated static let tag: Int64 = 0x51_4957_484C
  nonisolated static func eligible(_ event: CGEvent) -> Bool {
    acceptsInput(event) && event.flags.intersection(WheelKeys.mask).isEmpty
  }
  private nonisolated static func acceptsInput(_ event: CGEvent) -> Bool {
    let marker = event.getIntegerValueField(.eventSourceUserData)
    // Some high-resolution mice emit a phase-less, continuous HID wheel
    // event. Only reverse a physical single-axis tick in place. Never turn
    // gesture phases, momentum, diagonal swipes or posted pixels into ticks.
    if event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 {
      guard event.getIntegerValueField(.eventSourceUnixProcessID) == 0,
        event.getIntegerValueField(.eventSourceStateID) == Int64(CGEventSourceStateID.hidSystemState.rawValue),
        event.flags.intersection(WheelKeys.mask).isEmpty else { return false }
      let y = event.getIntegerValueField(.scrollWheelEventDeltaAxis1) != 0
        || event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) != 0
        || event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) != 0
      let x = event.getIntegerValueField(.scrollWheelEventDeltaAxis2) != 0
        || event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) != 0
        || event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2) != 0
      guard x != y else { return false }
    }
    return marker != tag && marker != ScrollDriver.tag
      && event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0
      && event.getIntegerValueField(.scrollWheelEventScrollPhase) == 0
      && event.getIntegerValueField(.scrollWheelEventDeltaAxis3) == 0
      && event.getIntegerValueField(.scrollWheelEventPointDeltaAxis3) == 0
      && event.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis3) == 0
  }
  @discardableResult
  nonisolated static func reverse(_ event: CGEvent, vertical: Bool = true, horizontal: Bool = false) -> Bool {
    guard eligible(event) else { return false }
    let fields: [CGEventField] =
      (vertical
        ? [
          .scrollWheelEventDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1,
          .scrollWheelEventPointDeltaAxis1,
        ] : [])
      + (horizontal
        ? [
          .scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2,
          .scrollWheelEventPointDeltaAxis2,
        ] : [])
    // Quartz recomputes fixed and pixel deltas when the line delta changes.
    // Snapshot every unit before writing, then restore the exact negated values.
    let original = fields.map { event.getIntegerValueField($0) }
    guard original.contains(where: { $0 != 0 }) else { return false }
    for (field, value) in zip(fields, original) {
      event.setIntegerValueField(field, value: 0 &- value)
    }
    return true
  }
  var precisionWheel = false { didSet { resetMotion() } }
  var phaseTrial = false { didSet { resetMotion() } }
  private(set) var longCaptureBypass = false
  func setLongCaptureBypass(_ active: Bool) {
    guard longCaptureBypass != active else { return }
    longCaptureBypass = active
    resetMotion()
  }
  private var phaseDestination: WheelDestination?
  private func resetMotion() {
    if let target = phaseDestination {
      phaseDestination = nil
      if destination() == target, let end = PixelScrollEvent.make(vertical: 0, horizontal: 0) {
        end.setIntegerValueField(.scrollWheelEventScrollPhase, value: 4)
        end.setIntegerValueField(.eventSourceUserData, value: Self.tag)
        end.flags = end.flags.subtracting(WheelKeys.mask)
        end.post(tap: .cgSessionEventTap)
      }
    }
    pulse?.invalidate()
    pulse = nil
    pulseFrame = .null
    motionClock = WheelClock()
    buffer = WheelBuffer()
    motionFlags = []
    motionProfile = nil
    motionApp = nil
    motionDevice = nil
  }
  func replaceDevices(_ devices: [WheelDevice]) {
    resetMotion()
    lastWheelDevice = nil
    lastFeedback = nil
    matcher.replace(devices)
    connectedDevices = devices
    deviceStatus = devices.isEmpty ? "未发现鼠标，请检查连接或输入监控权限" : "已连接 \(devices.count) 台"
  }

  func sampleDevice(connection: UInt64, nanoseconds: UInt64, horizontal: Bool) {
    matcher.sample(connection: connection, nanoseconds: nanoseconds, horizontal: horizontal)
  }

  private func observeDevices(scanning: Bool) -> Bool {
    monitor.start(collectSamples: !scanning, onChange: { [weak self] devices in
      self?.replaceDevices(devices)
    }, onSample: { [weak self] connection, time, horizontal in
      guard !scanning else { return }
      self?.sampleDevice(connection: connection, nanoseconds: time, horizontal: horizontal)
    })
  }

  func scanDevices() {
    guard editingDevices, !enabled else { return }
    if !observeDevices(scanning: true) {
      replaceDevices([])
      deviceStatus = "无法扫描，请检查系统设置中的输入监控权限"
    }
  }

  func closeDevices() {
    guard editingDevices else { return }
    editingDevices = false
    if !enabled { stopDevices() }
  }

  private func stopDevices() {
    monitor.stop()
    replaceDevices([])
    deviceStatus = "扫描后可为不同型号的鼠标设置滚轮"
  }

  func handle(_ event: CGEvent) -> Bool {
    if event.getIntegerValueField(.eventSourceUserData) == Self.tag { return false }
    guard Self.acceptsInput(event), event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else {
      resetMotion()
      return false
    }
    var origin = WheelFeedback.Origin.global
    var base = profile
    var connection: UInt64?
    if !deviceProfiles.isEmpty {
      let x = event.getIntegerValueField(.scrollWheelEventDeltaAxis2) != 0
        || event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) != 0
        || event.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis2) != 0
      let y = event.getIntegerValueField(.scrollWheelEventDeltaAxis1) != 0
        || event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) != 0
        || event.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1) != 0
      let device = matcher.take(nanoseconds: event.timestamp, horizontal: x)
      guard x != y, let device, let key = device.key else {
        report(.bypass(.unknownDevice))
        if lastWheelDevice != nil { lastWheelDevice = nil }
        resetMotion()
        return false
      }
      connection = device.id
      if motionDevice != connection { resetMotion() }
      if let custom = deviceProfiles[key] { base = custom; origin = .device }
      let label = device.name
      if lastWheelDevice != label { lastWheelDevice = label }
    }
    let app = rules.entries.isEmpty ? nil : foreground()
    guard let selected = rules.resolve(app?.id, global: base) else {
      if let id = app?.id, case .system = rules[id] { report(.bypass(.system)) }
      else if !rules.entries.isEmpty && app?.id == nil { report(.bypass(.unknownApp)) }
      else { report(.bypass(.excluded)) }
      resetMotion()
      return false
    }
    if let id = app?.id, case .custom = rules[id] { origin = .app }
    guard selected.active else {
      report(.routed(origin, reversed: false, smoothed: false))
      resetMotion()
      return false
    }
    let effectiveSmoothX = longCaptureBypass ? false : selected.smoothX
    let effectiveSmoothY = longCaptureBypass ? false : selected.smoothY
    guard let mode = selected.tuning.keys.mode(
      flags: event.flags, smoothX: effectiveSmoothX, smoothY: effectiveSmoothY)
    else {
      report(.bypass(.modifier))
      resetMotion()
      return false
    }
    func reverseInPlace() {
      let reversed = Self.reverse(event, vertical: selected.vertical, horizontal: selected.horizontal)
      report(.routed(origin, reversed: reversed, smoothed: false))
    }
    // Preserve fractional notches delivered by high-resolution wheels. Never round
    // them up to the configured minimum or suppress them in the pixel buffer.
    if event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 || (precisionWheel && [.scrollWheelEventFixedPtDeltaAxis1, CGEventField.scrollWheelEventFixedPtDeltaAxis2]
      .contains(where: { field in
        let value = event.getDoubleValueField(field)
        return value != 0 && value.rounded(.towardZero) != value
      })) {
      resetMotion()
      if event.flags.intersection(WheelKeys.mask).isEmpty { reverseInPlace() }
      else { report(.bypass(.modifier)) }
      return false
    }
    let globalDistance = origin == .global && matchNotches && !precisionWheel
    let delta = mode.displacement(event, tuning: selected.tuning, horizontal: selected.horizontal,
                                  vertical: selected.vertical, recoverLines: globalDistance)
    // An accelerator cannot affect a disabled axis. Preserve the native shortcut.
    if mode.multiplier > 1 && delta == nil {
      report(.bypass(.modifier))
      resetMotion()
      return false
    }
    // On permission loss pass through the original, unmodified wheel event.
    guard checkOutput(mode.x || mode.y) else { return false }
    let flags = event.flags.intersection(WheelKeys.mask)
    guard let delta, let target = destination() else {
      resetMotion()
      if mode.multiplier > 1 { report(.bypass(.switched)); return false }
      // A bound inversion key changes smoothing only. Keep direction settings
      // and avoid forwarding the key as a shortcut when passing through.
      if !flags.isEmpty { event.flags = event.flags.subtracting(WheelKeys.mask) }
      reverseInPlace()
      return false
    }
    if let app, target.foreground != app.pid {
      report(.bypass(.switched))
      resetMotion()
      return false
    }
    if flags != motionFlags || motionApp != app || motionProfile != selected { resetMotion() }
    motionDevice = connection
    motionProfile = selected
    motionApp = app
    motionFlags = flags
    guard followDisplay() else { return false }
    report(.routed(origin, reversed: (selected.vertical && delta.y != 0)
      || (selected.horizontal && delta.x != 0), smoothed: true))
    buffer.add(x: delta.x, y: delta.y, target: target, at: motionClock.sample(ProcessInfo.processInfo.systemUptime),
               mouse: globalDistance ? event : nil, multiplier: mode.multiplier, tuning: selected.tuning, feel: selected.feel)
    return true
  }
  private func tick() {
    let held = CGEventFlags(rawValue: UInt64(NSEvent.modifierFlags.rawValue)).intersection(
      WheelKeys.mask)
    guard held.isEmpty || held == motionFlags else {
      resetMotion()
      return
    }
    // destination() already reads the frontmost PID. Avoid a second workspace
    // lookup on every frame when application rules are enabled.
    let target = destination()
    guard let motionProfile, motionApp == nil || motionApp?.pid == target?.foreground else {
      resetMotion()
      return
    }
    guard checkOutput(true), followDisplay() else { return }
    let delta = buffer.take(
      target: target, at: motionClock.sample(ProcessInfo.processInfo.systemUptime), feel: motionProfile.feel,
      tuning: motionProfile.tuning)
    if delta.x != 0 || delta.y != 0 {
      guard let event = PixelScrollEvent.make(
        vertical: Int32(clamping: delta.y), horizontal: Int32(clamping: delta.x))
      else {
        restore("无法生成平滑事件")
        return
      }
      if phaseTrial, let target {
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phaseDestination == target ? 2 : 1)
        phaseDestination = target
      }
      event.flags = event.flags.subtracting(WheelKeys.mask)
      event.setIntegerValueField(.eventSourceUserData, value: Self.tag)
      event.post(tap: .cgSessionEventTap)
    }
    if !buffer.active { resetMotion() }
  }
  func start(trialOnly: Bool = true) -> String {
    guard !enabled else { return "已开启" }
    waitingForMouseTool = false
    recovery = nil
    let message = attemptStart(trialOnly: trialOnly)
    if enabled { return message }
    // A failed output check may already have supplied a more specific recovery action.
    if let recovery { return recovery }
    recovery = message
    return message
  }
  private func attemptStart(trialOnly: Bool) -> String {
    guard !damagedPreset else { return "保存的滚轮设置无法读取，请在恢复设置中处理" }
    guard !editingDevices else { return "请先完成设备设置" }
    let profiles = [profile] + Array(deviceProfiles.values)
    guard profiles.contains(where: { rules.hasActive(global: $0) }) else {
      return rules.allowlist ? "请先给列表中的应用设置反向或平滑" : "请先选择反向或平滑"
    }
    guard !conflictingMouseTool() else {
      waitingForMouseTool = !trialOnly && resumeOnLaunch
      return waitingForMouseTool ? "其他鼠标增强工具退出后将自动恢复滚轮增强" : "其他鼠标增强工具正在运行，未接管滚轮"
    }
    guard AXIsProcessTrusted() else { return "试滚未启动，请检查辅助功能权限。系统滚动未改变。" }
    guard checkOutput(profiles.contains(where: { rules.needsOutput(global: $0) })) else {
      return "暂时无法开启平滑滚动"
    }
    if !deviceProfiles.isEmpty && !observeDevices(scanning: false) {
      stopDevices()
      return "无法识别滚轮来源，请检查输入监控权限"
    }
    guard
      let tap = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .defaultTap,
        eventsOfInterest: 1 << CGEventType.scrollWheel.rawValue,
        callback: { _, type, event, ctx in
          if let ctx {
            let consume = MainActor.assumeIsolated {
              let owner = Unmanaged<Wheel>.fromOpaque(ctx).takeUnretainedValue()
              guard type == .scrollWheel else {
                owner.tapInterrupted(type)
                return false
              }
              return owner.handle(event)
            }
            if consume { return nil }
          }
          return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
      let runSource = CFMachPortCreateRunLoopSource(nil, tap, 0)
    else { stopDevices(); return "系统未允许接管，已保留原有滚动" }
    port = tap
    source = runSource
    CFRunLoopAddSource(CFRunLoopGetMain(), runSource, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    guard CGEvent.tapIsEnabled(tap: tap) else {
      stop()
      return "未能启用滚轮处理，已保留原有滚动"
    }
    #if !QIQIAO_STORE
      if !trialOnly, LogiConflictDetector.liveConflict() == nil {
        Task { await NativeLogiHIDTransport.resetStaleHiResWheelIfNeeded() }
      }
    #endif
    guard trialOnly else {
      rememberEnhancement()
      return changedPreset ? "滚轮增强已开启 · 参数未保存" : "滚轮增强已开启"
    }
    trial.begin { [weak self] in self?.restore("试滚结束") }
    return "10 秒内点保留，离开面板自动恢复"
  }
  func stop() {
    waitingForMouseTool = false
    lastTapTimeout = nil
    resetMotion()
    trial.keep()
    recovery = nil
    stopDevices()
    if let port {
      CGEvent.tapEnable(tap: port, enable: false)
      CFMachPortInvalidate(port)
    }
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    port = nil
    source = nil
  }
}

enum DesktopAccess {
  case sandbox, needsPermission, controls

  static func resolve(sandboxed: Bool, authorized: @autoclosure () -> Bool) -> Self {
    if sandboxed { return .sandbox }
    return authorized() ? .controls : .needsPermission
  }

  static func applications(_ apps: [Target], windows: [WindowSurface]) -> [Target] {
    WindowSurface.attach(windows, to: apps.filter(\.appOnly))
  }
}

extension Desktop {
  // macOS may leave stale AX frames for hidden or overflow icons. A placement
  // scan only needs visible endpoints, never titles or the entire system tree.
  func placementRows(_ apps: [Target]) async -> [BarPlacement] {
    guard !Task.isCancelled, AXIsProcessTrusted(), !apps.isEmpty else { return [] }
    // Bound concurrent AX requests. A slow app must not consume the whole
    // reveal interval. Each worker owns its AX handles and only returns geometry.
    let workers = min(6, apps.count)
    return await withTaskGroup(of: [BarPlacement].self) { group in
      for first in 0..<workers {
        group.addTask { [self] in
          var matches: [BarPlacement] = []
          for index in stride(from: first, to: apps.count, by: workers) {
            if Task.isCancelled { return [] }
            matches += placementItems(for: apps[index])
          }
          return matches
        }
      }
      var result: [BarPlacement] = []
      for await matches in group { result += matches }
      return result
    }
  }

  nonisolated private func placementItems(for app: Target) -> [BarPlacement] {
    let root = AXUIElementCreateApplication(app.pid)
    guard let launched = app.launched, AXUIElementSetMessagingTimeout(root, 0.06) == .success,
      let extras = attribute(root, "AXExtrasMenuBar"), CFGetTypeID(extras) == AXUIElementGetTypeID(),
      let children = attribute(extras as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement],
      !children.isEmpty, NSRunningApplication(processIdentifier: app.pid)?.processStartDate == launched
    else { return [] }
    return children.compactMap { child in
      guard !Task.isCancelled, let frame = bounds(child), visibleControl(child, pid: app.pid)
      else { return nil }
      return BarPlacement(bundle: app.bundle, pid: app.pid, frame: frame)
    }
  }

  struct BarPlacementScan: Equatable, Sendable {
    let visible: [BarPlacement]
    let pending: Set<pid_t>
  }

  // Distinguish headless apps (no AXExtrasMenuBar children) from apps whose
  // existing menu extra is still in transit (bounds/visibility/hit-test not yet ready).
  func placementScan(_ apps: [Target], on display: ShotDisplay) async -> BarPlacementScan {
    guard !Task.isCancelled, AXIsProcessTrusted(), !apps.isEmpty else {
      return .init(visible: [], pending: [])
    }
    let workers = min(6, apps.count)
    return await withTaskGroup(of: BarPlacementScan.self) { group in
      for first in 0..<workers {
        group.addTask { [self] in
          var visible: [BarPlacement] = []
          var pending: Set<pid_t> = []
          for index in stride(from: first, to: apps.count, by: workers) {
            if Task.isCancelled { return .init(visible: [], pending: []) }
            let state = placementState(for: apps[index], on: display)
            visible += state.visible
            pending.formUnion(state.pending)
          }
          return .init(visible: visible, pending: pending)
        }
      }
      var visible: [BarPlacement] = []
      var pending: Set<pid_t> = []
      for await state in group {
        visible += state.visible
        pending.formUnion(state.pending)
      }
      return .init(visible: visible, pending: pending)
    }
  }

  nonisolated private func placementState(for app: Target, on display: ShotDisplay) -> BarPlacementScan {
    let root = AXUIElementCreateApplication(app.pid)
    guard let launched = app.launched, AXUIElementSetMessagingTimeout(root, 0.06) == .success,
      let extras = attribute(root, "AXExtrasMenuBar"), CFGetTypeID(extras) == AXUIElementGetTypeID(),
      let children = attribute(extras as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement],
      !children.isEmpty, NSRunningApplication(processIdentifier: app.pid)?.processStartDate == launched
    else { return .init(visible: [], pending: []) }
    var visible: [BarPlacement] = []
    var hasInTransit = false
    for child in children {
      if Task.isCancelled { return .init(visible: [], pending: []) }
      guard let frame = bounds(child) else {
        hasInTransit = true
        continue
      }
      guard BarSystemItem.validFrame(frame), attribute(child, "AXHidden") as? Bool != true else {
        hasInTransit = true
        continue
      }
      guard visibleControl(child, pid: app.pid, frame: frame) else {
        hasInTransit = true
        continue
      }
      // An off-screen AX frame alone does not prove the item is on another display.
      guard BarPlacement.hosted(frame, on: display) else { continue }
      visible.append(BarPlacement(bundle: app.bundle, pid: app.pid, frame: frame))
    }
    return .init(visible: visible, pending: hasInTransit ? [app.pid] : [])
  }
}
