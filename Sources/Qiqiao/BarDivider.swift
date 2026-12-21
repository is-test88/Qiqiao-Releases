import AppKit
import Observation
import os

private let orderLog = Logger(subsystem: "io.github.is-test88.Qiqiao", category: "BarOrder")

private final class DividerGlyph: NSImageView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

enum DividerMode { case off, expanded, collapsed }
enum CompactGroupEdit {
  case startAndCollapse, collapse, refresh, release, none

  static func action(mode: DividerMode, grouped: Bool) -> Self {
    guard grouped else { return mode == .off ? .none : .release }
    switch mode {
    case .off: return .startAndCollapse
    case .expanded: return .collapse
    case .collapsed: return .refresh
    }
  }
}

enum DividerClick: Equatable {
  case menu, hold, nextSection, toggle, ignore

  static func route(_ type: NSEvent.EventType?, flags: NSEvent.ModifierFlags) -> Self {
    guard let type else { return .toggle } // Accessibility press without a mouse event.
    if type == .rightMouseUp { return .menu }
    guard type == .leftMouseUp, !flags.contains(.command) else { return .ignore }
    if flags.contains(.control) { return .menu }
    if flags.contains(.option) { return .hold }
    if flags.contains(.shift) { return .nextSection }
    return .toggle
  }
}

struct BarLayout {
  let divider: CGRect
  let anchor: CGRect
  let screen: CGRect

  static func safe(divider: CGRect, anchor: CGRect, screen: CGRect) -> Bool {
    !divider.isEmpty && !anchor.isEmpty && screen.contains(anchor)
      && divider.maxX <= anchor.minX + 1 && divider.maxX > screen.minX + 26
      && abs(divider.midY - anchor.midY) < 4
      && anchor.maxY >= screen.maxY - anchor.height
  }

  var safe: Bool { Self.safe(divider: divider, anchor: anchor, screen: screen) }

  func protects(_ point: CGPoint) -> Bool {
    // Include the upper edge and other icons the divider is about to hide.
    point.x >= screen.minX && point.x <= anchor.maxX
      && point.y >= min(anchor.minY, divider.minY) && point.y <= screen.maxY
  }
}

struct DividerSchedule {
  private(set) var automatic = false
  private var menus = 0
  private(set) var waitingForRow = false

  mutating func deferIfHidden(_ hidden: Bool) -> Bool {
    guard ready, hidden else { return false }
    waitingForRow = true
    return true
  }

  mutating func takePendingCollapse() -> Bool {
    guard ready, waitingForRow else { return false }
    resetWait()
    return true
  }

  mutating func resetWait() { waitingForRow = false }

  var trackingMenu: Bool { menus > 0 }
  var ready: Bool { automatic && menus == 0 }

  mutating func menu(tracking: Bool) {
    resetWait()
    menus = max(0, menus + (tracking ? 1 : -1))
  }
  mutating func expanded(automatic: Bool, from mode: DividerMode = .collapsed) {
    // A retained timeout must not hide icons while a new divider is being positioned.
    waitingForRow = false
    self.automatic = mode != .off && automatic
  }

  @MainActor static func timer(
    after seconds: Int, retryInterval: Duration = .seconds(1), retry: @escaping @MainActor (Int) -> Bool
  ) -> Task<Void, Never> {
    Task {
      if seconds > 0 {
        do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
      }
      var waited = 0
      while !Task.isCancelled && retry(waited) {
        waited += 1
        do { try await Task.sleep(for: retryInterval) } catch { return }
      }
    }
  }

  // Compact mode hides applications without moving a spacer. A pointer
  // parked on the menu bar does not extend the user-selected interval.
  func compactExpiry(pressed: Bool, movingItem: Bool) -> Expiry {
    guard automatic else { return .cancel }
    return trackingMenu || pressed || movingItem ? .wait : .collapse
  }

  enum Expiry { case cancel, wait, restart, collapse }

  func expiry(layout: BarLayout?, pointer: CGPoint, dragging: Bool, waited: Int = 0) -> Expiry {
    guard ready, let layout else { return .cancel }
    // Other apps' icons have no local mouseExited callback. Stop checking
    // after 30 seconds rather than keeping an idle menu bar timer alive.
    if dragging || layout.protects(pointer) { return waited < 30 ? .wait : .cancel }
    return waited == 0 ? .collapse : .restart
  }

  enum Check: Equatable {
    case keep
    case expand(automatic: Bool)
  }

  // A failed collapse stays expanded across hover changes and menu dismissal.
  static func check(_ layout: BarLayout?, width: CGFloat) -> Check {
    guard let layout, layout.safe, layout.divider.width >= width else {
      return .expand(automatic: false)
    }
    return .keep
  }
}

@MainActor @Observable final class BarDivider: NSObject {
  private var item: NSStatusItem?
  weak var anchor: NSStatusItem?
  private var placementID = UUID()
  private(set) var arrangementTask: Task<Void, Never>?
  var movingStatusItem = false
  var didCollapse: (() -> Void)?
  var arranging: Bool { arrangementTask != nil }
  func cancelArrangement() {
    arrangementTask?.cancel()
    repairTask?.cancel()
    repairTask = nil
  }
  func scheduleArrangement(delay: Duration = .milliseconds(400), action: @escaping @MainActor () async -> Void) {
    cancelArrangement()
    let token = UUID()
    placementID = token
    arrangementTask = Task { [weak self] in
      defer {
        // An edit or a repair shows the collapsed group before it moves icons.
        // However its arrangement ends, including being cancelled before it
        // starts, the group goes back unless a newer arrangement took over.
        if let self, placementID == token {
          collapseAfterArrangement()
          arrangementTask = nil
        }
      }
      do { try await Task.sleep(for: delay) } catch { return }
      guard !Task.isCancelled, self?.placementID == token else { return }
      await action()
    }
  }
  var placementItems: [(String, NSStatusItem?)] {
    [(BarPlacement.lock, lockItem.item), (BarPlacement.arrow, item),
      (ownerIdentifier() ?? "", anchor)] + visibility.substitutes.map { ($0.key, $0.value) }
  }
  func placementReady(in expected: DividerMode) -> Bool {
    mode == expected && !schedule.trackingMenu && anchorBound?() == true
      && !InputConflict.menuBar.isRunning
  }
  private var check: Task<Void, Never>?
  private var timeout: Task<Void, Never>?
  private var schedule = DividerSchedule()
  /// A menu is open somewhere in this app. Pauses automatic recovery.
  var menuTracking: Bool { schedule.trackingMenu }
  var automaticExpansion: Bool { mode == .expanded && schedule.automatic }
  var willAutoCollapse: Bool { mode == .expanded && schedule.automatic && seconds > 0 }
  private var tracking: [(NSView, NSTrackingArea)] = []
  private var attachments: [DividerAttachment] = []
  private var connection: DividerConnection?
  private var settle: Task<Void, Never>?
  private let dwell = DividerDwell()
  private var lastHover: TimeInterval?
  private var hoverArea: NSTrackingArea?
  var replaceAnchor: ((NSStatusItem) -> Void)?
  var repairAnchor: (() -> Void)?
  var anchorBound: (() -> Bool)?
  private let defaults: UserDefaults
  var collapseAtLaunch: Bool {
    didSet {
      guard collapseAtLaunch != oldValue else { return }
      if collapseAtLaunch { defaults.set(true, forKey: DividerPreferences.launchKey) }
      else { defaults.removeObject(forKey: DividerPreferences.launchKey) }
    }
  }
  private var pendingLaunch = false
  private var triggers: DividerPreferences {
    didSet {
      guard oldValue != triggers else { return }
      triggers.save(defaults)
      dwell.cancel()
      if oldValue.seconds != seconds {
        if mode == .expanded && schedule.automatic { watchExpandedControls() }
        arm()
      }
      if oldValue.hover != hover, item != nil {
        if decision(settled: false) == .ready { bindControls() }
        else { restoreControls() }
      }
      updateCollapsedHint()
    }
  }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    applicationMode = defaults.bool(forKey: "bar.applicationMode.v1")
    collapseAtLaunch = defaults.bool(forKey: DividerPreferences.launchKey)
    triggers = DividerPreferences.load(defaults)
    super.init()
  }

  var hover: DividerHover {
    get { triggers.hover }
    set { triggers.hover = newValue }
  }
  var seconds: Int {
    get { triggers.seconds }
    set { if DividerPreferences.delays.contains(newValue) { triggers.seconds = newValue } }
  }
  var blank: DividerBlankAction {
    get { triggers.blank }
    set { triggers.blank = newValue }
  }

  func resetTriggers() {
    optionShowsAll = false
    triggers = DividerPreferences()
    defaults.removeObject(forKey: DividerPreferences.key)
  }

  private func updateCollapsedHint() {
    guard mode == .collapsed else { return }
    let hint = compact ? "展开收起组 · ⌥ 点击显示全部 · 右键恢复" : "点箭头展开 · 空白单击" + blank.title + " · " + optionHint + " · ⇧ 翻组 · 右键恢复"
    item?.button?.toolTip = hint
    item?.button?.setAccessibilityHelp(hint)
  }

  private var width: CGFloat = 0
  private let visibility = BarVisibility()
  var visibilityTransitioning: Bool { visibility.isTransitioning }
  @ObservationIgnored var applyVisibility: (
    @MainActor (BarVisibilityPlan, Bool, @escaping @MainActor () -> Void, @escaping @MainActor () -> Void) -> Bool
  )?
  // See BarDividerResume.swift. Sleep, lock and display events are handled in
  // BarDivider itself; the clock is replaced in tests.
  var resume = BarResume()
  @ObservationIgnored var resumeTask: Task<Void, Never>?
  @ObservationIgnored var uptime: () -> Duration = { .seconds(ProcessInfo.processInfo.systemUptime) }
  /// This build's bundle identifier, which never belongs to a hidden group.
  @ObservationIgnored var ownerIdentifier: () -> String? = { Bundle.main.bundleIdentifier }
  /// A mouse button is held, for example in a Command-drag of an icon.
  @ObservationIgnored var pointerHeld: () -> Bool = { NSEvent.pressedMouseButtons != 0 }
  /// Whether the target display is currently awake and ready for menu bar inspection.
  @ObservationIgnored var displayReady: @MainActor (ShotDisplay) -> Bool = { $0.current }
  /// Whether our own icon is on screen and clickable. The app owns the geometry.
  var anchorReachable: (() -> Bool)?
  // See revealForArrangement(). An edit or a repair shows the collapsed group
  // while it moves the icons, and returns to the groups when it ends.
  private(set) var revealedForArrangement = false
  var orderRepair = BarOrderRepair()
  @ObservationIgnored private var arrangementWatchdog: Task<Void, Never>?
  @ObservationIgnored private var revealCheck: Task<Void, Never>?
  @ObservationIgnored private var repairTask: Task<Void, Never>?
  /// Reads the icons of a display that an edit may move. The app owns the scan.
  var revealedPlacements: (@MainActor (_ screen: NSScreen, _ display: ShotDisplay, _ rules: BarRules) async -> [BarPlacement]?)?
  /// Starts moving icons into the saved order.
  var repairOrder: (() -> Void)?
  /// Whether the app is currently idle enough for a background order repair.
  @ObservationIgnored var canRepairOrder: (() -> Bool)?
  var alignBoundary: (() -> Void)?
  var visibilityRules: (() -> BarRules?)?
  var canChooseInline: Bool {
    !compact || (!AppEnvironment.sandboxed && ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27)
  }

  var compact: Bool {
    if #available(macOS 27, *) { return true }
    return false
  }
  var applicationMode: Bool {
    didSet {
      defaults.set(applicationMode, forKey: "bar.applicationMode.v1")
      if !applicationMode { abandonResume(); keepOpen("已恢复全部图标") }
    }
  }
  private(set) var hidingPrivate = false

  func restoreVisibility(_ message: String) {
    hidingPrivate = false
    visibility.clear()
    keepOpen(message)
  }

  var hasExposedHiddenItems: Bool {
    compact && mode != .off && (mode == .collapsed || hidingPrivate) && visibility.hasExposedExcludedItems
  }

  @discardableResult
  func refreshVisibility(force: Bool = false) -> Bool {
    guard compact, mode != .off, mode == .collapsed || hidingPrivate else { return true }
    guard applicationMode, !AppEnvironment.sandboxed else {
      restoreVisibility("未接管图标，请启用按应用收展")
      return false
    }
    guard let rules = visibilityRules?(), let owner = ownerIdentifier() else {
      restoreVisibility("未接管图标，请先选择分组方案")
      return false
    }
    let hidden = (mode == .collapsed ? rules.normal : []) + rules.hidden
    if mode == .collapsed && !hidden.contains(where: {
      !$0.isEmpty && !$0.lowercased().hasPrefix("com.apple.") && $0.lowercased() != owner.lowercased()
    }) {
      abandonResume()
      expand(automatic: false)
      return true
    }
    if hidden.isEmpty && mode == .expanded {
      hidingPrivate = false
      visibility.clear()
      return true
    }
    let running = NSWorkspace.shared.runningApplications
    let always = rules.always
    guard let plan = BarVisibilityPlan(
      running: running.compactMap(\.bundleIdentifier),
      hidden: hidden, owner: owner, always: always) else {
      restoreVisibility("请先将应用加入收起组")
      return false
    }
    let apply = applyVisibility ?? { [visibility] plan, force, applied, failed in
      visibility.apply(plan, force: force, applied: applied, failed: failed)
    }
    guard apply(plan, force, { [weak self] in self?.activationHeld() }, {
      [weak self] in self?.activationFailed("无法保证其他图标可见，已展开。可改用下方浮条。")
    }) else {
      visibilityRefused("无法安全收起这组图标，已展开。可改用下方浮条。")
      return false
    }
    hidingPrivate = !rules.hidden.isEmpty
    return true
  }

  func foregroundChanged() { recheck() }

  func desktopSuspended(_ notification: Notification) {
    guard notification.name != NSWorkspace.activeSpaceDidChangeNotification else { return }
    if compact {
      collapseAfterArrangement()
      return
    }
    if mode == .collapsed { expand(automatic: false) }
  }
  private(set) var mode = DividerMode.off
  var changed: (() -> Void)?
  var notice: ((String) -> Void)?
  private(set) var recovery: String?
  var nextSection: (() -> Void)?

  private let lockItem = PrivateDividerItem()
  private let lockState = PrivateDividerState()
  private var lockCheck: Task<Void, Never>?
  var privateMode: DividerMode { lockState.mode }
  var editingPrivate = false
  private(set) var privateWarning: String?

  private var temporary = TemporaryReveal()
  private var temporaryTimer: Task<Void, Never>?
  private var restoreOuterAfterLock = false
  var showingAllTemporarily: Bool { temporary.active }
  var optionShowsAll = false {
    didSet {
      guard oldValue != optionShowsAll else { return }
      refreshHint()
      changed?()
    }
  }
  var optionHint: String {
    if optionShowsAll && (privateMode == .collapsed || showingAllTemporarily) {
      return showingAllTemporarily ? "⌥ 点击重新计时" : "⌥ 点击临时显示全部"
    }
    return compact ? "⌥ 点击显示全部" : "⌥ 点击保持展开"
  }

  private func refreshHint() {
    if mode == .collapsed { updateCollapsedHint(); return }
    guard mode == .expanded else { return }
    let action = compact ? "按应用收起" : showingAllTemporarily ? "恢复原布局" : "收起左侧图标"
    let hint = action + (compact ? " · " : " · ⌘ 拖动调整顺序 · ") + optionHint + " · ⇧ 翻组 · 右键恢复"
    item?.button?.toolTip = hint
    item?.button?.setAccessibilityLabel(action)
    item?.button?.setAccessibilityHelp(hint)
  }

  func optionClick(flags: NSEvent.ModifierFlags) {
    if TemporaryReveal.enabled(optionShowsAll, flags: flags)
      && (privateMode == .collapsed || showingAllTemporarily) {
      showAllTemporarily()
    } else if showingAllTemporarily {
      finishReveal(collapseOuter: false, resume: false)
    } else {
      hold()
    }
  }

  private func cancelTemporary() {
    temporaryTimer?.cancel()
    temporaryTimer = nil
    if temporary.active { unwatch() }
    temporary.cancel()
    restoreOuterAfterLock = false
  }

  @objc func showAllTemporarily() {
    guard item != nil, privateMode == .collapsed || showingAllTemporarily else { return }
    guard lockItem.connected, decision(settled: false) == .ready else {
      keepOpen("请检查分隔符位置后重试")
      return
    }
    var next = temporary
    guard let id = next.begin(outer: mode, inner: privateMode,
      pendingCollapse: restoreOuterAfterLock, automatic: schedule.automatic)
    else { return }
    if !showingAllTemporarily {
      releaseLock(remove: false)
      expand(automatic: false)
    }
    guard mode == .expanded, privateMode == .expanded else { return }
    rememberRow()
    if !temporary.active { watchControls() }
    temporary = next
    temporaryTimer?.cancel()
    refreshHint()
    changed?()
    temporaryTimer = TemporaryReveal.timer { [weak self] in self?.tryRestore(id) ?? true }
  }

  private var handlingMenuBar: Bool {
    schedule.trackingMenu || NSEvent.pressedMouseButtons != 0
      || layout?.protects(NSEvent.mouseLocation) == true
  }

  private func tryRestore(_ id: UUID) -> Bool {
    // A hidden row can stay offscreen for hours. Stop this timer and use
    // settled window/lock notifications to resume the same request.
    let hidden = menuBarHidden && lockItem.connected && decision(settled: false) == .ready
    let busy = !hidden && handlingMenuBar
    let valid = !hidden && !busy && mode == .expanded && privateMode == .expanded
      && lockItem.connected && lockLayout?.valid(hidden: false) == true
    switch temporary.expire(id, hidden: hidden, busy: busy, valid: valid) {
    case .stale, .awaitRow: break
    case .wait: return false
    case .release: keepOpen("分隔符位置已变化，已保持展开")
    case .restore(let collapseOuter): finishReveal(collapseOuter: collapseOuter)
    }
    return true
  }

  @objc func restoreTemporary() {
    guard let collapseOuter = temporary.originalCollapsed else { return }
    finishReveal(collapseOuter: collapseOuter)
  }

  private func finishReveal(collapseOuter: Bool, resume: Bool = true) {
    let restart = resume && !collapseOuter && temporary.resumeAutomatic
    cancelTemporary()
    refreshHint()
    hidePrivateItems()
    guard privateMode == .collapsed else {
      keepOpen("无法安全恢复分隔符，已保持展开")
      return
    }
    // Do not push the inner control off-screen until its new frame is verified.
    restoreOuterAfterLock = collapseOuter
    if restart {
      schedule.expanded(automatic: true, from: mode)
      arm()
    }
  }

  private var lockLayout: PrivateDividerLayout? {
    guard let current = reachableLayout, let window = lockItem.item?.button?.window,
      let screen = anchor?.button?.window?.screen, window.screen == screen,
      window.isVisible, decision(settled: false) == .ready
    else { return nil }
    return PrivateDividerLayout(inner: window.frame, outer: current,
      left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea)
  }

  func addPrivateDivider() {
    guard !compact else { return }
    guard mode != .off, privateMode == .off, item != nil else { return }
    expand(automatic: false)
    privateWarning = nil
    lockItem.changed = { [weak self] in self?.verifyLock() }
    lockItem.reveal = { [weak self] in self?.showPrivateItems() }
    lockState.installed()
    lockItem.install()
    verifyLock()
    changed?()
  }

  func hidePrivateItems() {
    guard privateMode == .expanded else { return }
    guard mode == .expanded else {
      expand(automatic: false)
      privateWarning = "请确认锁在箭头左侧，再收起最左区"
      return
    }
    let geometry = lockLayout
    guard lockItem.connected, let geometry, lockState.hide(layout: geometry) else {
      privateWarning = "请按住 ⌘ 将锁拖到箭头左侧，避开刘海后再试"
      verifyLock()
      return
    }
    privateWarning = nil
    lockItem.setHidden(true, screenWidth: geometry.outer.screen.width)
    expand(automatic: false)
  }

  private func releaseLock(remove: Bool) {
    cancelTemporary()
    if remove { optionShowsAll = false }
    lockCheck?.cancel()
    lockCheck = nil
    privateWarning = nil
    if remove {
      lockState.remove()
      lockItem.remove()
    } else {
      lockState.reveal()
      lockItem.setHidden(false, screenWidth: 0)
    }
  }

  func showPrivateItems() {
    releaseLock(remove: false)
    expand(automatic: false)
  }

  func removePrivateDivider() {
    releaseLock(remove: true)
    expand(automatic: false)
  }

  private func verifyLock() {
    guard privateMode != .off, lockCheck == nil else { return }
    lockCheck = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
      guard !Task.isCancelled, let self else { return }
      lockCheck = nil
      let connected = lockItem.connected
      if connected && mode == .expanded && privateMode == .collapsed
        && (schedule.trackingMenu || NSEvent.pressedMouseButtons != 0) {
        verifyLock()
        return
      }
      // Without the display the hidden lock has no geometry to fail. A later
      // notification or recheck verifies it against the row that returns.
      if connected, mode == .expanded, privateMode == .collapsed, menuBarHidden { return }
      if lockState.verify(outer: mode, connected: connected, layout: lockLayout) {
        if temporary.waitingForRow != nil, !menuBarHidden,
          let id = temporary.takeVisibleRequest()
        {
          temporaryTimer = TemporaryReveal.timer(after: .zero) { [weak self] in
            self?.tryRestore(id) ?? true
          }
        }
        rememberRow()
        if restoreOuterAfterLock {
          // A menu or drag may have started while AppKit settled the inner width.
          if handlingMenuBar { verifyLock(); return }
          restoreOuterAfterLock = false
          if mode == .expanded && privateMode == .collapsed { collapseIfExpanded() }
        }
        return
      }
      let removed = privateMode == .off
      releaseLock(remove: removed)
      expand(automatic: false)
      let message = removed ? "锁已移除，请重新添加" : "锁位置异常，已取消收起"
      privateWarning = message
      recovery = message
      notice?(message)
    }
  }

  private func watchExpandedControls() {
    unwatch()
    guard !compact else { return }
    guard privateMode == .collapsed || (schedule.automatic && seconds > 0) else { return }
    watchControls()
    rememberRow()
    // Changing the divider width settles asynchronously after expansion.
    verify(after: .milliseconds(180))
  }

  private func watchControls() {
    for case let window? in [anchor?.button?.window, item?.button?.window] {
      for name in Self.changes {
        NotificationCenter.default.addObserver(
          self, selector: #selector(windowChanged(_:)), name: name, object: window)
      }
    }
  }

  func keepOpen(_ message: String) {
    endArrangement()
    releaseLock(remove: false)
    guard mode != .off else { return }
    expand(automatic: false)
    recovery = message
    notice?(message)
  }

  // Revalidate even when AppKit replaced a status item's window and there
  // is no longer a geometry notification from the original window.
  func recheck() {
    if compact {
      if mode != .off && (anchor?.isVisible != true || anchorBound?() != true) {
        repairAnchor?()
        suspend("已显示全部图标")
      } else {
        tryResume()
      }
      return
    }
    verifyLock()
    guard item != nil, settle == nil else { return }
    if decision(settled: false) != .ready {
      restoreControls()
    } else {
      verify(after: .milliseconds(180))
    }
  }

  private var currentConnection: DividerConnection {
    DividerConnection(button: item?.button, anchor: anchor?.button)
  }

  private func decision(settled: Bool) -> DividerConnection.Decision {
    let interactive = item?.isVisible == true && anchor?.isVisible == true
      && item?.button?.target === self && item?.button?.action == #selector(click)
      && item?.button?.isEnabled == true && anchorBound?() == true
    return currentConnection.decision(
      previous: connection, interactive: interactive, settled: settled)
  }

  private func clearTracking() {
    dwell.cancel()
    hoverArea = nil
    for view in attachments {
      view.changed = nil
      view.removeFromSuperview()
    }
    attachments.removeAll()
    for (button, area) in tracking { button.removeTrackingArea(area) }
    tracking.removeAll()
  }

  private func bindControls() {
    clearTracking()
    guard let item else { return }
    item.button?.target = self
    item.button?.action = #selector(click)
    item.button?.isEnabled = true
    item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    for case let button? in [item.button, anchor?.button] {
      var options: NSTrackingArea.Options = [.activeAlways, .inVisibleRect, .mouseEnteredAndExited]
      let listens = button === item.button && hover != .off
      if listens { options.insert(.mouseMoved) }
      let area = NSTrackingArea(rect: .zero, options: options, owner: self)
      button.addTrackingArea(area)
      tracking.append((button, area))
      let attachment = DividerAttachment(frame: .zero)
      attachment.setAccessibilityElement(false)
      button.addSubview(attachment)
      attachments.append(attachment)
      attachment.changed = { [weak self, weak attachment] in
        Task { @MainActor [weak self, weak attachment] in
          guard let attachment, attachment.changed != nil else { return }
          self?.recheck()
        }
      }
      if listens { hoverArea = area }
    }
    connection = currentConnection
  }

  private func restoreControls() {
    guard let item, settle == nil else { return }
    repairAnchor?()
    if !item.isVisible { item.isVisible = true }
    bindControls()
    keepOpen("自动收起已暂停，请检查分隔符位置")
    checkAttachment()
  }

  private func checkAttachment() {
    guard settle == nil else { return }
    settle = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
      guard let self, !Task.isCancelled, item != nil else { return }
      settle = nil
      switch decision(settled: true) {
      case .ready:
        if pendingLaunch && collapseAtLaunch && !schedule.trackingMenu && NSEvent.pressedMouseButtons == 0 {
          collapseIfExpanded()
        }
        pendingLaunch = false
      case .repair:
        bindControls()
        expand(automatic: false)
      case .remove:
        stop()
        repairAnchor?()
        notice?("分隔符已移除，可在「菜单栏」中重新添加")
      }
    }
  }

  #if PREVIEW_FIXTURES
    func previewPrivateDivider(temporaryPreview: Bool = false) {
      mode = .expanded
      lockState.installed()
      let outer = BarLayout(divider: CGRect(x: 500, y: 776, width: 24, height: 24),
        anchor: CGRect(x: 600, y: 776, width: 24, height: 24),
        screen: CGRect(x: 0, y: 0, width: 1000, height: 800))
      _ = lockState.hide(layout: PrivateDividerLayout(
        inner: CGRect(x: 300, y: 776, width: 24, height: 24), outer: outer, left: nil, right: nil))
      if temporaryPreview {
        optionShowsAll = true
        _ = temporary.begin(outer: .collapsed, inner: privateMode)
        lockState.reveal()
      }
      editingPrivate = true
    }

    func previewRecovery() {
      mode = .expanded
      recovery = "请给七巧图标留出空间后再收起"
    }
  #endif

  // Restore the saved grouping even if the target apps launch after us.
  func shouldRestoreGroups(_ rules: BarRules?, owner: String) -> Bool {
    guard applicationMode, let rules else { return false }
    return BarVisibilityPlan(running: [], hidden: rules.normal + rules.hidden,
      owner: owner, always: rules.always) != nil
  }

  func restoreAtLaunch() {
    guard mode == .off, item == nil else { return }
    if compact {
      guard applicationMode, !AppEnvironment.sandboxed,
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27 else { return }
    } else if !collapseAtLaunch { return }
    start()
    if compact {
      if shouldRestoreGroups(visibilityRules?(), owner: Bundle.main.bundleIdentifier ?? "") {
        collapseIfExpanded()
      }
    } else { pendingLaunch = collapseAtLaunch && item != nil }
  }

  func start() {
    guard mode == .off, item == nil else { return }
    guard
      !InputConflict.menuBar.isRunning
    else {
      notice?("请先退出其他菜单栏管理工具，再开启分隔")
      return
    }
    // Application visibility needs only the main item. Never allocate or resize a spacer.
    if compact {
      guard applicationMode, !AppEnvironment.sandboxed,
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27 else { return }
      mode = .expanded
    } else {
      let divider = NSStatusBar.system.statusItem(withLength: 24)
      item = divider
      divider.autosaveName = "Qiqiao.Divider.v1"
      bindControls()
      checkAttachment()
    }
    for name in [NSMenu.didBeginTrackingNotification, NSMenu.didEndTrackingNotification] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(menuChanged(_:)), name: name, object: nil)
    }
    expand(automatic: !compact)
    if compact && !arranging { notice?("在七巧的「菜单栏」页展开或收起图标") }
    if !compact && !collapseAtLaunch && !arranging { notice?("按住 ⌘ 将要收起的图标拖到分隔符左边") }
  }

  @objc private func click() {
    let event = NSApp.currentEvent
    dwell.cancel()
    let window = item?.button?.window
    let screen = window?.screen
    switch DividerClick.resolve(
      event, window: window, mode: compact ? .expanded : mode, blank: blank, layout: reachableLayout,
      left: screen?.auxiliaryTopLeftArea, right: screen?.auxiliaryTopRightArea, lastHover: lastHover)
    {
    case .menu:
      guard let event, let button = item?.button else { return }
      let menu = NSMenu()
      if canCollapseBoth {
        menu.addItem(withTitle: "收起锁和箭头左侧的两区", action: #selector(collapseBoth), keyEquivalent: "").target = self
      }
      if showingAllTemporarily {
        menu.addItem(withTitle: "立即恢复原布局", action: #selector(restoreTemporary), keyEquivalent: "").target = self
      } else if privateMode == .collapsed {
        menu.addItem(withTitle: "临时显示全部", action: #selector(showAllTemporarily), keyEquivalent: "").target = self
      }
      if !compact && !showingAllTemporarily {
        menu.addItem(withTitle: tiled ? "退出原生平铺" : "原生平铺", action: #selector(toggleTiles), keyEquivalent: "").target = self
      }
      menu.addItem(withTitle: showingAllTemporarily ? "显示全部并保持" : "立即展开并保持", action: #selector(hold), keyEquivalent: "").target = self
      menu.addItem(withTitle: "移除分隔符并恢复", action: #selector(stop), keyEquivalent: "").target = self
      NSMenu.popUpContextMenu(menu, with: event, for: button)
    case .hold:
      if let event, event.modifierFlags.contains(.option) { optionClick(flags: event.modifierFlags) }
      else { hold() }
    case .nextSection: nextSection?()
    case .toggle: toggle()
    case .ignore: break
    }
  }

  // The user chose to keep every icon on screen. A pause the system caused
  // is forgotten, so nothing collapses the bar again on its own.
  @objc func hold() {
    abandonResume()
    expand(automatic: false)
  }

  private var layout: BarLayout? {
    guard let bar = anchor?.button?.window, let window = item?.button?.window,
      let screen = bar.screen, screen == window.screen
    else { return nil }
    return BarLayout(divider: window.frame, anchor: bar.frame, screen: screen.frame)
  }

  private var reachableLayout: BarLayout? {
    guard let layout, let screen = anchor?.button?.window?.screen,
      anchor?.isVisible == true, item?.isVisible == true,
      anchor?.button?.window?.isVisible == true, item?.button?.window?.isVisible == true,
      layout.reachable(left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea)
    else { return nil }
    return layout
  }

  // The last geometry that passed while the menu bar was on the display.
  private var validatedRow: BarLayout?

  private func rememberRow() {
    if let layout = reachableLayout { validatedRow = layout }
  }

  // Off the display is not the same as out of reach: wait for the row to return.
  private var menuBarHidden: Bool {
    guard let validatedRow, let bar = anchor?.button?.window,
      let window = item?.button?.window
    else { return false }
    return validatedRow.takenOffDisplay(
      anchor: bar.frame, divider: window.frame, anchorVisible: bar.isVisible,
      dividerVisible: window.isVisible, screen: bar.screen?.frame)
  }

  private static let changes = [
    NSWindow.didMoveNotification, NSWindow.didResizeNotification,
    NSWindow.didChangeScreenNotification, NSWindow.willCloseNotification,
    NSWindow.didChangeOcclusionStateNotification,
  ]

  @ObservationIgnored private weak var collapsedGlyph: DividerGlyph?

  // Keep the glyph over the 24-point active edge, even if the system centers
  // the status button's own image inside a very wide overflow item.
  private func showCollapsedArrow(_ button: NSStatusBarButton) {
    button.image = nil
    let glyph = DividerGlyph(image: NSImage(systemSymbolName: "chevron.left",
      accessibilityDescription: nil) ?? NSImage())
    glyph.setAccessibilityElement(false)
    glyph.translatesAutoresizingMaskIntoConstraints = false
    button.addSubview(glyph)
    NSLayoutConstraint.activate([
      glyph.centerYAnchor.constraint(equalTo: button.centerYAnchor),
      glyph.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -5),
      glyph.widthAnchor.constraint(equalToConstant: 14),
      glyph.heightAnchor.constraint(equalToConstant: 16),
    ])
    collapsedGlyph = glyph
  }

  private func unwatch() {
    collapsedGlyph?.removeFromSuperview()
    collapsedGlyph = nil
    check?.cancel()
    check = nil
    for name in Self.changes {
      NotificationCenter.default.removeObserver(self, name: name, object: nil)
    }
  }

  @objc private func windowChanged(_ notification: Notification) {
    dwell.cancel()
    verifyLock()
    verify(after: .milliseconds(120))
  }

  // Coalesce a burst without postponing recovery indefinitely during a drag.
  private func verify(after delay: Duration) {
    guard check == nil,
      mode == .collapsed || (mode == .expanded && schedule.automatic && seconds > 0)
    else { return }
    check = Task { [weak self] in
      do { try await Task.sleep(for: delay) } catch { return }
      guard !Task.isCancelled, let self else { return }
      self.check = nil
      guard self.mode != .off else { return }
      if self.decision(settled: false) != .ready {
        self.restoreControls()
      } else if self.menuBarHidden {
        // Nothing is reachable while the menu bar is off the display. Keep the
        // collapsed width and check again once the system brings the row back.
        return
      } else if self.mode == .expanded {
        guard let layout = self.reachableLayout else { return }
        self.validatedRow = layout
        // The original delay already elapsed. Recheck the pointer and drag
        // state before touching either divider, even for the first visible frame.
        if self.schedule.takePendingCollapse() { self.arm(resuming: true) }
      } else if let layout = self.reachableLayout,
        DividerSchedule.check(layout, width: self.width) == .keep {
        self.validatedRow = layout
      } else {
        self.keepOpen("请给七巧图标留出空间后再收起")
      }
    }
  }

  @objc func toggle() {
    if showingAllTemporarily { restoreTemporary(); return }
    if mode == .collapsed {
      abandonResume()
      expand()
      return
    }
    collapseIfExpanded()
  }

  var canCollapseBoth: Bool { mode == .expanded && privateMode == .expanded }

  @objc func collapseBoth() {
    guard canCollapseBoth else { return }
    finishReveal(collapseOuter: true)
  }

  // AppKit can restore the two items in reverse order. Only swap our own
  // controls, and only if the new anchor and arrow would both be reachable.
  private func alignControls() {
    guard let layout, let screen = anchor?.button?.window?.screen,
      let arrow = item, let main = anchor, let replaceAnchor,
      layout.anchor.maxX <= layout.divider.minX,
      BarLayout(divider: layout.anchor, anchor: layout.divider, screen: layout.screen)
        .reachable(left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea)
    else { return }
    unwatch()
    clearTracking()
    item = main
    anchor = arrow
    replaceAnchor(arrow)
    main.button?.title = ""
    bindControls()
  }

  // Applying membership does not require a successful synthetic drag. Never
  // expose the private group while waiting for a stable row or an idle mouse.
  // `reveal`: the edit will move icons, so the collapsed group stays on
  // screen for the arrangement instead of being hidden at once.
  @discardableResult
  func applyCompactGroups(grouped: Bool, reveal: Bool = false) -> Bool {
    guard compact else { return false }
    let action = CompactGroupEdit.action(mode: mode, grouped: grouped)
    if grouped && !applicationMode { applicationMode = true }
    switch action {
    case .none: return true
    case .release:
      // Nothing is left to collapse, so no arrangement may hide the bar later.
      abandonResume()
      endArrangement()
      expand(automatic: false)
      return true
    case .startAndCollapse:
      start()
      if reveal { return revealForArrangement() }
      collapseIfExpanded()
    case .collapse:
      if reveal { return revealForArrangement() }
      collapseIfExpanded()
    case .refresh:
      if reveal { return revealForArrangement() }
      guard refreshVisibility() else { return false }
      changed?()
    }
    return mode == .collapsed
  }

  // A collapsed icon can only be moved while it is on screen. An edit or a
  // repair therefore shows the ordinary group for the arrangement. The hidden
  // group is not part of an edit and stays hidden throughout.
  // `collapseAfterArrangement()` returns to the saved groups.
  func revealForArrangement() -> Bool {
    guard compact, mode != .off else { return false }
    revealedForArrangement = true
    arrangementWatchdog?.cancel()
    arrangementWatchdog = Task { [weak self] in
      // An edit can be superseded without another arrangement taking over.
      do { try await Task.sleep(for: .seconds(45)) } catch { return }
      self?.collapseAfterArrangement()
    }
    let privateItems = !(visibilityRules?()?.hidden.isEmpty ?? true)
    if privateItems, hidingPrivate {
      // The request in place keeps the hidden group hidden until the system
      // accepts the one for that group alone, so it is never shown in between.
      expand(automatic: true)
      // A request refused at once has ended the arrangement and shown everything.
      guard hidingPrivate, revealedForArrangement else { return false }
    } else {
      expand(automatic: false)
      if privateItems {
        hidingPrivate = true
        if !refreshVisibility() {
          endArrangement()
          return false
        }
      }
    }
    // The arrangement owns the bar: no auto-collapse timer runs meanwhile.
    timeout?.cancel()
    timeout = nil
    schedule.expanded(automatic: false, from: mode)
    recovery = nil
    changed?()
    return true
  }

  // Ends an edit or a repair by returning to the saved groups.
  func collapseAfterArrangement() {
    guard revealedForArrangement else { return }
    endArrangement()
    collapseIfExpanded()
  }

  private func endArrangement() {
    revealedForArrangement = false
    arrangementWatchdog?.cancel()
    arrangementWatchdog = nil
  }

  // A routine reveal never moves icons. Once they have settled, look once so
  // a group that came back out of place is repaired after the next collapse.
  private func inspectRevealedOrder() {
    guard compact, mode == .expanded, !revealedForArrangement, revealedPlacements != nil,
      let owner = ownerIdentifier(), let rules = visibilityRules?(),
      BarVisibilityPlan(running: [], hidden: rules.normal, owner: owner) != nil else { return }
    revealCheck?.cancel()
    revealCheck = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
      guard let self, !Task.isCancelled, self.mode == .expanded, !self.revealedForArrangement,
        !self.arranging, self.visibilityRules?() == rules,
        let screen = self.anchor?.button?.window?.screen, let display = ShotDisplay.read(screen),
        self.displayReady(display), let read = self.revealedPlacements else { return }
      guard let items = await read(screen, display, rules),
        !Task.isCancelled, self.mode == .expanded, !self.revealedForArrangement,
        self.displayReady(display), self.anchor?.button?.window?.screen === screen,
        !self.arranging, self.visibilityRules?() == rules,
        let ordered = BarPlacement.matchesSavedOrder(
          items, rules: rules, owner: owner, requireNormal: true) else { return }
      orderLog.notice(
        "Revealed order \(ordered ? "matches" : "differs from", privacy: .public) the saved groups. count=\(items.count)")
      self.orderRepair.revealed(ordered: ordered)
    }
  }

  // The icons are hidden again, so moving them no longer competes with the
  // pointer that just collapsed the group.
  private func scheduleOrderRepair() {
    repairTask?.cancel()
    repairTask = nil
    guard repairOrder != nil, orderRepair.canSchedule else { return }
    repairTask = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
      for _ in 0..<20 {
        guard let self, !Task.isCancelled, self.mode == .collapsed, !self.arranging,
          self.orderRepair.canSchedule else { return }
        if !self.pointerHeld(), !self.movingStatusItem, !self.menuTracking,
          !InputConflict.menuBar.isRunning, self.canRepairOrder?() != false
        {
          guard self.orderRepair.take() else { return }
          self.repairTask = nil
          self.repairOrder?()
          return
        }
        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
      }
    }
  }

  func collapseIfExpanded() {
    pendingLaunch = false
    if showingAllTemporarily { finishReveal(collapseOuter: true); return }
    restoreOuterAfterLock = false
    guard mode == .expanded else { return }
    if compact {
      revealCheck?.cancel()
      revealCheck = nil
      guard anchor?.isVisible == true, anchorBound?() == true else {
        repairAnchor?()
        resume.suspend(at: uptime())
        keepOpen("暂时无法收起，已显示全部图标")
        scheduleResume()
        return
      }
      timeout?.cancel()
      schedule.expanded(automatic: false)
      recovery = nil
      endArrangement()
      resume.beginAttempt()
      mode = .collapsed
      if refreshVisibility() {
        changed?()
        if mode == .collapsed {
          didCollapse?()
          scheduleOrderRepair()
        }
      } else if resume.inFlight {
        // A request rejected before reaching visibility.apply() has not been
        // recorded by visibilityRefused yet.
        resume.record(at: uptime(), succeeded: false)
        scheduleResume()
      }
      return
    }
    guard decision(settled: false) == .ready else { restoreControls(); return }
    alignControls()
    guard let item else { return }
    timeout?.cancel()
    schedule.expanded(automatic: false)
    guard let current = reachableLayout else {
      keepOpen("请按住 ⌘ 将分隔符移到七巧左侧，避开刘海")
      return
    }
    recovery = nil
    width = current.screen.width
    validatedRow = current
    lastHover = nil
    tiled = false
    mode = .collapsed
    unwatch()
    watchControls()
    resize(item, to: width + 128)
    if let button = item.button { showCollapsedArrow(button) }
    verify(after: .milliseconds(420))
    updateCollapsedHint()
    item.button?.setAccessibilityLabel(compact ? "展开收起组" : "展开左侧图标")
    changed?()
  }

  @objc private func menuChanged(_ notification: Notification) {
    dwell.cancel()
    schedule.menu(tracking: notification.name == NSMenu.didBeginTrackingNotification)
    if temporary.waitingForRow != nil { recheck() }
    // Compact expiry keeps its original deadline across menu tracking.
    if !compact { arm() }
  }
  @objc private func mouseEntered(_ event: NSEvent) {
    timeout?.cancel()
    schedule.resetWait()
    if temporary.waitingForRow != nil { recheck() }
  }
  @objc private func mouseExited(_ event: NSEvent) {
    dwell.cancel()
    arm()
  }

  private var canReveal: Bool {
    guard mode == .collapsed, hover != .off, decision(settled: false) == .ready,
      let layout = reachableLayout, let screen = item?.button?.window?.screen
    else { return false }
    return hover.eligible(
      layout: layout, left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea,
      pointer: NSEvent.mouseLocation, pressed: NSEvent.pressedMouseButtons != 0,
      modified: !NSEvent.modifierFlags.intersection([.shift, .option, .command, .control]).isEmpty,
      menu: schedule.trackingMenu)
  }

  @objc private func mouseMoved(_ event: NSEvent) {
    // A mouseMoved event has no guaranteed trackingArea. Verify its owning window.
    guard mode == .collapsed, let hoverArea, let button = item?.button,
      let window = button.window, event.window === window,
      button.trackingAreas.contains(where: { $0 === hoverArea })
    else { return }
    dwell.move(eligible: canReveal, delay: .milliseconds(hover.rawValue)) { [weak self] in
      guard let self, canReveal else { return }
      expand()
      lastHover = ProcessInfo.processInfo.systemUptime
    }
  }

  private func arm(resuming: Bool = false) {
    timeout?.cancel()
    schedule.resetWait()
    guard mode == .expanded, schedule.automatic, compact || schedule.ready, seconds > 0 else { return }
    let delay = seconds
    timeout = DividerSchedule.timer(after: resuming ? 0 : delay,
      retryInterval: compact ? .milliseconds(125) : .seconds(1)) { [weak self] waited in
      guard let self, self.mode == .expanded, self.seconds == delay else { return false }
      if self.compact {
        switch self.schedule.compactExpiry(pressed: NSEvent.pressedMouseButtons != 0,
          movingItem: self.movingStatusItem) {
        case .wait: return true
        case .collapse: self.collapseIfExpanded()
        case .cancel, .restart: break
        }
        return false
      }
      let hidden = self.menuBarHidden && self.decision(settled: false) == .ready
      if self.schedule.deferIfHidden(hidden) { return false }
      switch self.schedule.expiry(
        layout: self.layout, pointer: NSEvent.mouseLocation,
        dragging: NSEvent.pressedMouseButtons != 0, waited: waited)
      {
      case .cancel: break
      case .collapse: self.collapseIfExpanded()
      case .restart: self.arm()
      case .wait: return true
      }
      return false
    }
  }

  private(set) var tiled = false
  private var previousCollapse = false
  @objc func toggleTiles() {
    guard !compact, mode != .off, !showingAllTemporarily else { return }
    if tiled {
      tiled = false
      expand(automatic: false)
      if previousCollapse { collapseIfExpanded() }
    } else {
      previousCollapse = mode == .collapsed
      tiled = true
      expand(automatic: false)
      notice?("图标由系统排布。放不下时可用聚合工具条查找应用")
    }
  }

  enum Speed: String, CaseIterable { case system = "系统默认", fast = "快速", instant = "立即" }
  var speed = Speed.system {
    didSet { item?.button?.layer?.removeAnimation(forKey: "dividerFade") }
  }

  private func resize(_ item: NSStatusItem, to length: CGFloat) {
    guard speed != .system else { item.length = length; return }
    let duration = speed == .fast && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.09 : 0
    NSAnimationContext.runAnimationGroup { context in
      context.duration = duration
      context.allowsImplicitAnimation = duration > 0
      item.length = length
    }
    if duration > 0, let button = item.button {
      button.wantsLayer = true
      let transition = CATransition()
      transition.duration = duration
      button.layer?.add(transition, forKey: "dividerFade")
    }
  }

  func expand(automatic: Bool = true) {
    pendingLaunch = false
    cancelTemporary()
    unwatch()
    lockCheck?.cancel()
    lockCheck = nil
    dwell.cancel()
    if compact {
      guard mode != .off else { return }
      repairTask?.cancel()
      repairTask = nil
      if automatic, resume.inFlight { abandonResume() }
      let wasCollapsed = mode == .collapsed && !revealedForArrangement && automatic
      if !automatic || !hidingPrivate {
        hidingPrivate = false
        visibility.clear()
      }
      recovery = nil
      schedule.expanded(automatic: automatic, from: mode)
      mode = .expanded
      if hidingPrivate && !refreshVisibility() { return }
      arm()
      changed?()
      if wasCollapsed { inspectRevealedOrder() }
      return
    }
    guard let item else { return }
    let needsRepair = decision(settled: false) != .ready
    if needsRepair {
      releaseLock(remove: false)
      repairAnchor?()
      if !item.isVisible { item.isVisible = true }
      bindControls()
      checkAttachment()
    }
    resize(item, to: tiled ? 20 : 24)
    item.button?.image = NSImage(
      systemSymbolName: "chevron.right", accessibilityDescription: "收起图标")
    item.button?.alignment = .center
    item.button?.imagePosition = .imageOnly
    recovery = nil
    schedule.expanded(automatic: automatic && !tiled && !needsRepair, from: mode)
    mode = .expanded
    if hidingPrivate && !refreshVisibility() { return }
    refreshHint()
    watchExpandedControls()
    verifyLock()
    arm()
    changed?()
  }

  @objc func stop() {
    collapseAtLaunch = false
    shutdown()
    if compact { applicationMode = false }
  }

  func shutdown() {
    abandonResume()
    endArrangement()
    revealCheck?.cancel()
    revealCheck = nil
    repairTask?.cancel()
    repairTask = nil
    orderRepair = BarOrderRepair()
    cancelArrangement()
    pendingLaunch = false
    speed = .system
    tiled = false
    editingPrivate = false
    releaseLock(remove: true)
    unwatch()
    NotificationCenter.default.removeObserver(self)
    timeout?.cancel()
    timeout = nil
    schedule = DividerSchedule()
    settle?.cancel()
    settle = nil
    clearTracking()
    connection = nil
    validatedRow = nil
    visibility.clear()
    hidingPrivate = false
    if let item {
      item.length = 24
      NSStatusBar.system.removeStatusItem(item)
    }
    self.item = nil
    lastHover = nil
    mode = .off
    recovery = nil
    changed?()
  }
}
