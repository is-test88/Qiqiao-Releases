import SwiftUI

enum CycleAction: Equatable {
  case move(Int), group(Int)
  case search, first, last, clearQuery
  case type(String)
  case erase, confirm, cancel, ignore

  static func read(_ event: NSEvent, searching: Bool) -> Self {
    guard event.type == .keyDown else { return .ignore }
    if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
      event.keyCode == 3 { return .search }
    if searching, event.modifierFlags.contains(.command), !event.modifierFlags.contains(.control),
      event.keyCode == 51 { return .clearQuery }
    guard event.modifierFlags.intersection([.command, .control]).isEmpty else { return .cancel }
    switch event.keyCode {
    case 53: return .cancel
    case 115: return .first
    case 119: return .last
    case 116: return .group(-1)
    case 121: return .group(1)
    case 123, 126: return .move(-1)
    case 124, 125: return .move(1)
    case 36, 76: return .confirm
    case 51, 117: return .erase
    case 48:
      // Carbon already delivers both Option-Tab chords.
      return event.modifierFlags.contains(.option)
        ? .ignore : .move(event.modifierFlags.contains(.shift) ? -1 : 1)
    default: break
    }
    guard let text = event.charactersIgnoringModifiers, !text.isEmpty,
      text.unicodeScalars.allSatisfy({
        !CharacterSet.controlCharacters.contains($0) && !(0xf700...0xf8ff).contains($0.value)
      })
    else { return .cancel }
    if !searching {
      switch text.lowercased() {
      case "h", "k": return .move(-1)
      case "j", "l": return .move(1)
      case "/": return .search
      default: break
      }
    }
    return .type(text)
  }
}

extension CycleAppearance {
  func scopeForCycle(trusted: Bool) -> WindowScope {
    appsOnly || !trusted ? .all : windowScope
  }
}

struct CycleList {
  private var searchIndex = TargetNameIndex.CycleSearch()
  private var snapshot: [Target]?
  private(set) var rows: [Target] = []
  private(set) var cursor = 0
  private(set) var query = ""
  private(set) var explicitSearch = false
  private(set) var directSearch = false
  mutating func openSearch() {
    directSearch = true
    explicitSearch = true
  }
  mutating func replaceQuery(_ text: String) {
    let value = String(text.prefix(64))
    guard value != query else { return }
    let selected = current?.id
    query = value
    cursor = 0
    filter(keeping: selected)
  }
  private var groups: CycleGroups?
  var canJumpGroups: Bool { groups?.canJump == true }
  func groupPosition(for id: UUID) -> (index: Int, count: Int)? { groups?.position(id) }
  private var start = 0
  private let capacity: Int
  init(capacity: Int = 5) { self.capacity = max(1, capacity) }
  private var pointer: CGPoint?
  var loading: Bool { snapshot == nil }
  var hasCandidates: Bool { snapshot?.isEmpty == false }
  var searching: Bool { explicitSearch || !query.isEmpty }
  var current: Target? { rows.indices.contains(cursor) ? rows[cursor] : nil }
  mutating func move(_ step: Int) {
    guard loading || !rows.isEmpty else { return }
    cursor += step
    if !rows.isEmpty {
      cursor = (cursor % rows.count + rows.count) % rows.count
      start = max(0, min(cursor - capacity / 2, rows.count - capacity))
    }
  }
  mutating func freeze(
    _ targets: [Target], order: [pid_t], sorting: CycleOrder = .front, active: pid_t? = nil,
    rules: CycleRules = CycleRules(), scope: WindowScope = .all, grouped: Bool = false,
    desktopScope: DesktopScope = .all
  ) {
    guard loading else { return }
    // Apply exclusions before freezing so search cannot bring hidden rows back.
    let candidates = scope == .all && desktopScope == .all && rules.items.isEmpty ? targets : targets.filter { row in
      scope.allows(row) && desktopScope.allows(row) && rules.allows(row)
    }
    let ranked = sorting.sorted(candidates, priority: order)
    let sorted = grouped ? CycleGroups.ordered(ranked) : ranked
    if grouped { groups = CycleGroups([]) }
    snapshot = sorted
    // Pending moves are relative to the foreground app. If it isn't listed,
    // the first forward press enters at the first row, reverse at the last.
    if query.isEmpty {
      if let active, let original = targets.first(where: { $0.pid == active }),
        let index = sorted.firstIndex(where: { $0.id == original.id })
      {
        cursor += index
      } else if cursor > 0 {
        cursor -= 1
      }
    }
    filter()
  }
  private mutating func filter(keeping selection: UUID? = nil) {
    guard let snapshot else { return }
    let terms = query.folding(options: .widthInsensitive, locale: nil)
      .split(whereSeparator: \.isWhitespace).map(String.init)
    if terms.isEmpty {
      // Never auto-confirm the first window after a space-only search.
      searchIndex.clear()
      rows = query.isEmpty ? snapshot : []
    } else {
      // A phrase template can contain part of a title. Keep it local to
      // this pass and only retain derived spellings between keystrokes.
      var numbered = NumberedPhrases()
      rows = snapshot.filter { searchIndex.matches($0, terms: terms, numbered: &numbered) }
    }
    if groups != nil { groups = CycleGroups(rows) }
    if let selection { cursor = rows.firstIndex { $0.id == selection } ?? 0 }
    start = 0
    move(0)
  }
  mutating func edit(_ action: CycleAction) {
    switch action {
    case .search:
      // Changing how we confirm must not move the cursor, even during a scan.
      explicitSearch = true
      return
    case .first, .last:
      guard !rows.isEmpty else { return }
      move((action == .first ? 0 : rows.count - 1) - cursor)
      return
    case .clearQuery:
      explicitSearch = true
      query = ""
    case .erase:
      guard !query.isEmpty else { return }
      query.removeLast()
    case .type(let text):
      guard query.count + text.count <= 64 else { return }
      query += text
    case .group(let direction):
      guard let current, let destination = groups?.destination(from: current.id, direction: direction)
      else { return }
      move(destination - cursor)
      return
    case .move(let step):
      move(step)
      return
    default: return
    }
    let selected = current?.id
    cursor = 0
    filter(keeping: selected)
  }
  // A stationary pointer must not override a keyboard selection when the list scrolls.
  mutating func anchor(_ point: CGPoint) { pointer = point }
  mutating func hover(_ id: UUID, at point: CGPoint) {
    guard let pointer else {
      anchor(point)
      return
    }
    guard hypot(point.x - pointer.x, point.y - pointer.y) >= 3,
      let index = visible.firstIndex(where: { $0.id == id })
    else { return }
    anchor(point)
    cursor = index
  }
  var visible: ArraySlice<Target> { rows[start..<min(rows.count, start + capacity)] }
}
struct CycleRelease {
  enum Decision { case wait, confirm, cancel }
  private var released: ContinuousClock.Instant?

  mutating func decision(
    at now: ContinuousClock.Instant, held: Bool, list: CycleList, pointerDown: Bool = false
  ) -> Decision {
    // A button dispatches on mouse-up. Let that action win over Option release.
    if !list.directSearch && !list.loading && !list.hasCandidates { return held ? .wait : .cancel }
    if list.explicitSearch || held || pointerDown {
      released = nil
      return .wait
    }
    let first = released ?? now
    released = first
    guard first.duration(to: now) <= .milliseconds(850) else { return .cancel }
    if list.loading { return .wait }
    return list.current == nil ? .cancel : .confirm
  }
}

// Only touches delivered to our visible panel participate. One step per contact sequence.
struct CycleSwipe {
  private var origin: CGPoint?
  private var count = 0
  private var fired = false

  mutating func update(fingers: Int, center: CGPoint) -> CycleAction? {
    if fingers == 0 { self = Self(); return nil }
    guard !fired, fingers == 3 || fingers == 4 else { origin = nil; return nil }
    guard let origin, count == fingers else {
      self.origin = center
      count = fingers
      return nil
    }
    let dx = center.x - origin.x
    guard abs(dx) >= 0.12, abs(dx) > 1.5 * abs(center.y - origin.y) else { return nil }
    fired = true
    let step = dx > 0 ? 1 : -1
    return fingers == 3 ? .move(step) : .group(step)
  }
}

private final class CycleTouchView: NSView {
  var navigate: ((CycleAction) -> Void)?
  private var swipe = CycleSwipe()
  override func touchesBegan(with event: NSEvent) { sample(event) }
  override func touchesMoved(with event: NSEvent) { sample(event) }
  override func touchesEnded(with event: NSEvent) { sample(event) }
  override func touchesCancelled(with event: NSEvent) { swipe = CycleSwipe() }

  private func sample(_ event: NSEvent) {
    let touches = event.touches(matching: .touching, in: self).filter { $0.type == .indirect && !$0.isResting }
    let n = CGFloat(max(touches.count, 1))
    let center = touches.reduce(CGPoint.zero) {
      CGPoint(x: $0.x + $1.normalizedPosition.x / n, y: $0.y + $1.normalizedPosition.y / n)
    }
    if let action = swipe.update(fingers: touches.count, center: center) { navigate?(action) }
  }
}

private final class CyclePanel: NSPanel {
  override var canBecomeKey: Bool { true }
  var handle: ((NSEvent) -> Void)?
  private(set) var pointerDown = false
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown {
      // Let AppKit compose text, including the arrows and Return used by the IME.
      if let editor = firstResponder as? NSTextView, editor.isFieldEditor,
        editor.hasMarkedText() || (![53, 36, 76, 48, 125, 126, 116, 121, 115, 119].contains(event.keyCode)
          && !event.modifierFlags.contains(.option)
          && event.modifierFlags.intersection([.command, .control]).isEmpty) {
        super.sendEvent(event)
        return
      }
      handle?(event)
      return
    }
    if event.type == .leftMouseDown { pointerDown = true }
    super.sendEvent(event)
    if event.type == .leftMouseUp { pointerDown = false }
  }
}

@MainActor @Observable final class WindowCycle: NSObject, NSWindowDelegate {
  @ObservationIgnored var workspaceTarget: () -> Target? = { nil }
  private let ordinary = Catalog()
  private let chronological = Catalog()
  private var usesChronology = false
  private var catalog: Catalog { usesChronology ? chronological : ordinary }
  private(set) var wantsThumbnails = false
  var previewDesktop: Desktop? {
    guard wantsThumbnails, !applicationOnly else { return nil }
    return catalog.desktop
  }
  private var activeBinding: CycleBinding?
  private var bindings: [CycleBinding] = []

  func configureBindings(_ values: [CycleBinding]) {
    bindings = values
    updateTracking()
  }
  private var panel: CyclePanel?
  private var task: Task<Void, Never>?
  var isCycling: Bool { task != nil || panel != nil }
  @ObservationIgnored private var lastInput = ContinuousClock.now
  private weak var model: Model?
  private(set) var list = CycleList()
  private(set) var appearance = CycleAppearance()
  private(set) var layout = CycleLayout(appearance: .init(), available: CGSize(width: 500, height: 284))
  var applicationOnly: Bool { appearance.appsOnly || !catalog.trusted }
  var searchLimit: String? {
    guard !appearance.appsOnly, !list.loading else { return nil }
    switch catalog.access {
    case .sandbox: return "仅搜索应用"
    case .needsPermission: return "仅搜应用 · 需辅助功能权限"
    case .controls:
      return catalog.rows.contains { $0.appOnly && !$0.surfaces.isEmpty } ? "部分窗口仅能搜应用名" : nil
    }
  }
  private func configure(_ value: CycleAppearance, available: CGSize) {
    appearance = value
    let previews = value.style == .detail && !value.appsOnly && !AppEnvironment.sandboxed
      && UserDefaults.standard.bool(forKey: "cycle.windowImages.v1") && AXIsProcessTrusted()
      && CGPreflightScreenCaptureAccess()
    layout = CycleLayout(appearance: value, available: available, previews: previews)
    wantsThumbnails = previews
    list = CycleList(capacity: layout.capacity)
  }
  @ObservationIgnored private var recency = CycleRecency()
  override init() {
    super.init()
    NotificationCenter.default.addObserver(
      self, selector: #selector(updateTracking), name: CycleOrder.changed, object: nil)
    updateTracking()
  }
  @ObservationIgnored private var tracking = false
  @objc private func updateTracking() {
    if (!CycleOrder.preference.chronological || CycleAppearance.load().appsOnly)
      && !bindings.contains(where: { $0.order.chronological && !$0.appsOnly }) {
      chronological.stopTimeOrder()
    }
    let enabled = CycleOrder.preference == .recent || bindings.contains { $0.order == .recent }
    guard tracking != enabled else { return }
    tracking = enabled
    recency = CycleRecency()
    let center = NSWorkspace.shared.notificationCenter
    for name in [
      NSWorkspace.didActivateApplicationNotification,
      NSWorkspace.didTerminateApplicationNotification,
    ] {
      if enabled {
        center.addObserver(
          self, selector: #selector(applicationChanged(_:)), name: name, object: nil)
      } else {
        center.removeObserver(self, name: name, object: nil)
      }
    }
  }
  @objc private func applicationChanged(_ notification: Notification) {
    guard tracking else { return }
    guard
      let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    else { return }
    recency.update(
      app.processIdentifier,
      active: notification.name == NSWorkspace.didActivateApplicationNotification)
  }
  private func order(_ sorting: CycleOrder, active: pid_t?, snapshot: [[String: Any]]?) -> [pid_t] {
    guard sorting == .front || sorting == .recent else { return [] }
    var ids = [pid_t]()
    if let active { ids.append(active) }
    if sorting == .recent { ids += recency.ids }
    if let windows = snapshot {
      for row in windows where row[kCGWindowLayer as String] as? Int == 0 {
        if let pid = row[kCGWindowOwnerPID as String] as? pid_t { ids.append(pid) }
      }
    }
    return ids
  }
  private func makePanel(in frame: CGRect? = nil) -> CyclePanel {
    let window = CyclePanel(
      contentRect: CGRect(origin: .zero, size: layout.size),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    if wantsThumbnails { window.sharingType = .none }
    window.level = .popUpMenu
    window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    window.hidesOnDeactivate = false
    window.delegate = self
    window.acceptsMouseMovedEvents = true
    window.handle = { [weak self] event in
      guard let self else { return }
      self.lastInput = .now
      let action = CycleAction.read(event, searching: self.list.searching)
      switch action {
      case .confirm: if self.list.current != nil { self.confirm() }
      case .cancel: self.cancel()
      case .ignore: break
      default:
        self.list.anchor(NSEvent.mouseLocation)
        self.list.edit(action)
      }
    }
    let touch = CycleTouchView(frame: CGRect(origin: .zero, size: layout.size))
    touch.allowedTouchTypes = [.indirect]
    touch.navigate = { [weak self, weak window] action in
      guard let self, let window, panel === window, window.isKeyWindow,
        !window.ignoresMouseEvents, !list.loading else { return }
      lastInput = .now
      list.anchor(NSEvent.mouseLocation)
      list.edit(action)
    }
    let host = NSHostingView(rootView: CycleView(owner: self))
    host.frame = touch.bounds
    host.autoresizingMask = [.width, .height]
    touch.addSubview(host)
    window.contentView = touch
    if let frame {
      window.setFrameOrigin(CGPoint(x: (frame.midX - layout.size.width / 2).rounded(),
                                    y: (frame.midY - layout.size.height / 2).rounded()))
    } else {
      window.center()
    }
    panel = window
    return window
  }
  #if PREVIEW_FIXTURES
    func fixture(_ mode: String) -> NSView {
      let grouped = mode == "--cycle-group"
      let apps = mode == "--cycle-apps"
      let style: CycleStyle = mode == "--cycle-icons" ? .icon : mode == "--cycle-titles" ? .title : .detail
      let size: CycleSize = apps ? .large : style == .title ? .compact : .regular
      let theme: CycleTheme
      if mode == "--cycle-night" { theme = .night }
      else if CommandLine.arguments.contains("--cycle-clay") { theme = .clay }
      else if mode == "--cycle" || mode == "--cycle-cards" || style != .detail { theme = .system }
      else { theme = .clay }
      configure(CycleAppearance(style: style, size: size, appsOnly: apps, theme: theme, grouped: grouped),
                available: CGSize(width: 1280, height: 800))
      if mode == "--cycle-cards" {
        layout = CycleLayout(appearance: appearance, available: CGSize(width: 1280, height: 800), previews: true)
        list = CycleList(capacity: layout.capacity)
      }
      let window = makePanel()
      list.anchor(NSEvent.mouseLocation)
      catalog.access = .controls
      var items = ["项目进度", "设计评审", "设计文稿", "讨论记录", "本周计划", "待办事项"].map {
        Target(pid: getpid(), name: "七巧文稿", detail: $0, appOnly: false)
      }
      if apps {
        items = ["七巧文稿", "演示", "本地日历", "归档", "音乐"].enumerated().map { i, name in
          Target(pid: -pid_t(i + 1), name: name, detail: i == 1 ? "未检测到可见窗口" : "1 个可见窗口",
            appOnly: true, hidden: i == 3)
        }
      } else if style != .detail {
        items[1].detail = "七巧设计评审 · 窗口切换与多屏交互的可用性验证记录 · 第五版"
        items[1].minimized = true
        items[2].hidden = true
      }
      if !apps { items[2].fullScreen = true }
      if grouped {
        for i in [3, 5] {
          items[i] = Target(pid: -2, name: "七巧日历", detail: items[i].detail, appOnly: false,
            bundle: "demo.calendar")
        }
        items[4] = Target(pid: -3, name: "备忘录", detail: "本周计划", appOnly: false,
          bundle: "demo.notes")
      }
      list.freeze(items, order: [], grouped: grouped)
      func key(_ code: UInt16, _ text: String) {
        let event = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .option,
          timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text,
          charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
        window.sendEvent(event)
      }
      key(125, "")
      precondition(list.current?.id == items[1].id)
      if grouped {
        precondition(list.groupPosition(for: items[1].id)?.count == 3)
        key(121, "")
        precondition(list.current?.id == items[3].id)
        key(116, "")
        precondition(list.current?.id == items[0].id)
        key(125, "")
        precondition(list.current?.id == items[1].id)
      }
      if mode == "--cycle-search" || mode == "--cycle-empty" {
        key(44, "/")
        key(12, "q")
        key(12, "q")
        precondition(list.explicitSearch && list.rows.count == items.count)
        key(6, "z")
        precondition(list.current == nil)
        if mode == "--cycle-search" {
          key(51, "")
          key(125, "")
          precondition(list.current?.id == items[1].id)
        }
      }
      // This snapshot checks keyboard selection. A live pointer crossing the panel
      // during the render delay must not replace the selection or confirm a target.
      window.ignoresMouseEvents = true
      if CommandLine.arguments.contains("--strip-backdrop") {
        window.contentView = NSHostingView(rootView: CycleView(owner: self)
          .padding(24)
          .background(LinearGradient(colors: [.indigo, .cyan, .white, .orange, .pink],
            startPoint: .topLeading, endPoint: .bottomTrailing)))
        window.setContentSize(CGSize(width: layout.size.width + 48, height: layout.size.height + 48))
        window.center()
      }
      window.orderFrontRegardless()
      FileHandle.standardOutput.write(Data("fixture-window=\(window.windowNumber)\n".utf8))
      return window.contentView!
    }
  #endif
  func advance(_ step: Int, model: Model, binding: CycleBinding? = nil, search: Bool = false) {
    CyclePointer.cancel()
    // A different chord during the same Option hold starts its own list without confirming the old one.
    if task != nil && (binding != activeBinding || (list.explicitSearch && !search)) { cancel() }
    lastInput = .now
    let pointer = NSEvent.mouseLocation
    if task != nil {
      list.anchor(pointer)
      list.move(step)
      return
    }
    guard let rules = model.shortcut.cycleRules ?? (search ? try? CycleRules.load() : nil),
      !rules.pauses(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    else {
      if search { model.say("窗口切换已暂停，请检查切换例外") }
      return
    }
    let frame = (NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main)?.visibleFrame
    activeBinding = binding
    let sorting = binding?.order ?? CycleOrder.preference
    var preferences = CycleAppearance.load()
    if let binding { preferences.appsOnly = binding.appsOnly }
    usesChronology = sorting.chronological && !preferences.appsOnly
    configure(preferences, available: frame?.insetBy(dx: 12, dy: 12).size ?? CGSize(width: 500, height: 284))
    list.anchor(pointer)
    list.move(step)
    if search { list.openSearch() }
    self.model = model
    let active = NSWorkspace.shared.frontmostApplication?.processIdentifier
    // Scoped to this synchronous refresh. Never cache titles or reuse a stale list.
    let snapshot = sorting == .front || sorting == .recent ? WindowSurface.onScreenRows() : nil
    let priority = order(sorting, active: active, snapshot: snapshot)
    catalog.filters.desktopScope = appearance.desktopScope
    catalog.refresh(bar: false, applicationsOnly: appearance.appsOnly,
                    timeRules: sorting.chronological ? rules : nil, snapshot: snapshot)
    let started = lastInput
    var presentation = CyclePresentation(delay: appearance.delay, animated: appearance.animated,
      reduced: model.reduced || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    let window = makePanel(in: frame)
    // Own keyboard input immediately, but don't intercept clicks on an invisible panel.
    window.animationBehavior = .none
    window.ignoresMouseEvents = !search
    window.alphaValue = search ? 1 : 0
    window.makeKeyAndOrderFront(nil)
    task = Task {
      var release = CycleRelease()
      while !Task.isCancelled {
        guard window.isKeyWindow, list.explicitSearch || lastInput.duration(to: .now) < .seconds(20) else {
          cancel()
          return
        }
        if !catalog.loading && list.loading {
          var rows = catalog.rows
          if let workspace = workspaceTarget() { rows.append(workspace) }
          list.freeze(
            rows, order: priority, sorting: sorting, active: active, rules: rules,
            scope: appearance.scopeForCycle(trusted: catalog.trusted),
            grouped: appearance.grouped && !applicationOnly, desktopScope: appearance.desktopScope)
          guard list.directSearch || list.hasCandidates || appearance.desktopScope != .all || (!applicationOnly && appearance.windowScope != .all) else {
            cancel()
            return
          }
        }
        let held = CGEventSource.flagsState(.combinedSessionState).contains(.maskAlternate)
        switch release.decision(at: .now, held: held, list: list, pointerDown: window.pointerDown) {
        case .confirm:
          confirm()
          return
        case .cancel:
          cancel()
          return
        case .wait: break
        }
        let visual = presentation.frame(elapsed: started.duration(to: .now), held: held, searching: list.searching)
        if window.alphaValue != visual.opacity {
          if visual.visible && window.ignoresMouseEvents {
            list.anchor(NSEvent.mouseLocation)
            window.ignoresMouseEvents = false
          }
          window.alphaValue = visual.opacity
        }
        // A settled search is driven by the panel's key, pointer and resign events.
        // Only a held shortcut needs to keep sampling the Option key.
        if list.explicitSearch && !list.loading { return }
        do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
      }
    }
  }
  func windowDidResignKey(_ notification: Notification) {
    guard let panel, notification.object as? NSWindow === panel else { return }
    cancel()
  }
  func updateSearch(_ text: String) {
    guard panel != nil, list.explicitSearch else { return }
    list.anchor(NSEvent.mouseLocation)
    list.replaceQuery(text)
  }
  func beginSearch() {
    guard panel != nil else { return }
    lastInput = .now
    list.anchor(NSEvent.mouseLocation)
    list.edit(.search)
  }
  func hover(_ row: Target) {
    let point = NSEvent.mouseLocation
    guard let panel, !panel.ignoresMouseEvents, !list.loading else { return }
    list.hover(row.id, at: point)
  }
  func confirm(_ row: Target? = nil) {
    // An obsolete button callback must not dismiss the new list or confirm its cursor.
    if let row, !list.visible.contains(where: { $0.id == row.id }) { return }
    guard let selected = row ?? list.current, let model
    else {
      cancel()
      return
    }
    if selected.pid == getpid(), selected.bundle == Bundle.main.bundleIdentifier {
      cancel()
      if workspaceTarget() != nil { model.reveal() }
      return
    }
    catalog.open(selected, bar: false, model: model)
    cancel()
  }
  func suspend() {
    CyclePointer.cancel()
    cancel()
    chronological.stopTimeOrder()
  }

  func cancel() {
    guard panel != nil || task != nil else { return }
    task?.cancel()
    task = nil
    activeBinding = nil
    panel?.handle = nil
    panel?.delegate = nil
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
    catalog.clear()
    list = CycleList()
  }
}
