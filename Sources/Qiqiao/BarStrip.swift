import SwiftUI

@MainActor @Observable final class BarStrip {
  struct Services {
    let apps: @MainActor () -> [Target]
    let access: @MainActor () -> DesktopAccess
    let scan: @MainActor ([Target]) async -> [Target]
    let valid: @MainActor (Target) -> Bool
    var iconSource: Desktop? = nil
    let activate: @MainActor (Target) -> Bool
    let press: @MainActor (Target) async -> Bool

    @MainActor static func live() -> Self {
      let desktop = Desktop()
      return Self(apps: {
        NSWorkspace.shared.runningApplications.compactMap { app in
          guard !app.isTerminated, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
            app.activationPolicy == .regular || app.activationPolicy == .accessory,
            let bundle = app.bundleIdentifier, let date = app.processStartDate
          else { return nil }
          return Target(pid: app.processIdentifier, name: app.localizedName ?? bundle,
            detail: "", appOnly: true, bundle: bundle, launched: date)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
      }, access: {
        DesktopAccess.resolve(sandboxed: AppEnvironment.sandboxed, authorized: AXIsProcessTrusted())
      }, scan: { await desktop.scan($0, bar: true) },
      valid: { BarStrip.instance($0) != nil },
      iconSource: desktop, activate: {
        guard let app = BarStrip.instance($0) else { return false }
        return WindowActivation.activateApplication(app, appOnly: true)
      },
      press: { await desktop.perform($0, bar: true, input: nil) })
    }
  }

  private static func instance(_ row: Target) -> NSRunningApplication? {
    guard row.pid > 0, let date = row.launched,
      let app = NSRunningApplication(processIdentifier: row.pid), !app.isTerminated,
      app.bundleIdentifier == row.bundle, app.processStartDate == date else { return nil }
    return app
  }

  private let source: Catalog
  private let injected: Services?
  @ObservationIgnored private var session: Services?
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var delayed: Task<Void, Never>?
  @ObservationIgnored private var panel: Popup?
  @ObservationIgnored var showManagement: () -> Void = {}
  @ObservationIgnored private var images: [UUID: NSImage] = [:]
  private var suspended = false
  private var scanning = false
  private var revision: UUID?
  private var generation = UUID()
  private var rows: [Target] = []
  private let searchIndex = TargetNameIndex()
  private(set) var searchFocus: UUID?
  private var cursor: UUID?
  var highlighted: Target? {
    let items = page.items
    guard let cursor else { return items.first }
    return items.first { $0.id == cursor }
  }

  func navigate(_ step: Int) {
    let current = page
    guard !current.items.isEmpty else { return }
    let next = (current.items.firstIndex { $0.id == cursor } ?? 0) + step.signum()
    if current.items.indices.contains(next) {
      cursor = current.items[next].id
    } else if next < 0 && current.page > 0 {
      turn(-1)
      cursor = page.items.last?.id
    } else if next >= current.items.count && current.page + 1 < current.pages {
      turn(1)
      cursor = page.items.first?.id
    }
  }

  var query = "" {
    didSet { if oldValue != query { cursor = nil; anchor = 0; message = "" } }
  }

  func beginSearch(reduced: Bool) {
    cursor = nil
    searchFocus = UUID()
    if !visible { present(reduced: reduced) }
    else { panel?.makeKeyAndOrderFront(nil) }
  }
  private(set) var collapsedOnly = false
  private var section = BarSection.ordinary
  // Store the chosen item offset. Repeatedly rounding a page number on
  // compact / relaxed changes would eventually drift back to the first page.
  private var anchor = 0
  private(set) var capacity = 8
  private(set) var pinned = false
  private(set) var loading = false
  private(set) var visible = false
  private(set) var message = ""

  private let defaults: UserDefaults
  private(set) var spacing: BarStripSpacing
  var width: CGFloat {
    guard collapsedOnly else { return spacing.width(capacity: capacity) }
    let count = CGFloat(page.pages > 1 ? capacity : max(1, page.items.count))
    let controls: CGFloat = 54 + (page.pages > 1 ? 44 : 0) + (pinned ? 23 : 0)
    if page.items.isEmpty || searchFocus != nil { return spacing.width(capacity: capacity) }
    return min(spacing.width(capacity: capacity), max(112, controls + count * 32 + (count - 1) * spacing.gap))
  }
  var height: CGFloat { collapsedOnly ? 36 + (searchFocus == nil ? 0 : 32) + (showCaption ? 24 : 0) : 124 }
  private var showCaption = false
  func fitRibbon(caption: Bool) {
    guard collapsedOnly else { return }
    showCaption = caption
    if let screen = panel?.screen?.visibleFrame ?? availableFrame { reflow(in: screen) }
  }
  @ObservationIgnored private var availableFrame: CGRect?

  init(source: Catalog, services: Services? = nil, defaults: UserDefaults = .standard) {
    self.defaults = defaults
    spacing = BarStripSpacing(defaults: defaults)
    self.source = source
    injected = services
  }

  var allowed: Bool {
    let state = source.barStorage
    return !state.blocksList && !state.temporary && (state.mode == .session || state.mode == .automatic)
  }

  private var rules: BarRules { source.barLibrary.layouts.selected?.rules ?? BarRules() }

  var page: BarStripPage {
    let safe = allowed && revision == source.barLibrary.revision
    let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let candidates = safe ? rows : []
    let filtered = key.isEmpty ? candidates : candidates.filter { $0.matches(key, index: searchIndex) }
    return BarStripPage(rows: filtered, rules: rules, section: section, page: anchor / capacity, capacity: capacity, collapsedOnly: collapsedOnly)
  }

  func previewGlyphs(for items: [Target]) -> [UUID: CGImage] {
    guard collapsedOnly, !suspended, allowed, session?.access() == .controls,
      CGPreflightScreenCaptureAccess() else { return [:] }
    // A filter or page break must not make two extras from one app look unique.
    let counts = Dictionary(grouping: rows.filter { !$0.appOnly }, by: BarRecovery.Owner.init)
    return source.arrangementGlyphs.preview(items.filter {
      (counts[BarRecovery.Owner($0)]?.count ?? 0) <= 1
    })
  }

  func glyphs(for rows: [Target]) async -> [UUID: CGImage] {
    guard let desktop = session?.iconSource, !suspended, allowed else { return [:] }
    let images = await BarGlyphs.load(rows.filter { !$0.appOnly }, desktop: desktop)
    guard !Task.isCancelled, !suspended, allowed, session?.access() == .controls,
      CGPreflightScreenCaptureAccess() else { return [:] }
    if collapsedOnly && !images.isEmpty {
      source.arrangementGlyphs.replace(self.rows.filter { !$0.appOnly }, images: images)
    }
    return images
  }

  func icon(_ row: Target) -> NSImage? {
    #if PREVIEW_FIXTURES
      if let symbol = symbols[row.id] {
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(paletteColors: [.systemOrange, .systemTeal, .systemIndigo]))
      }
    #endif
    if let symbol = row.systemSymbol { return NSImage(systemSymbolName: symbol, accessibilityDescription: row.name) }
    guard row.appOnly || collapsedOnly else { return nil }
    if let image = images[row.id] { return image }
    let image = Self.instance(row)?.icon
    images[row.id] = image
    return image
  }

  private func reset() {
    generation = UUID()
    delayed?.cancel()
    delayed = nil
    task?.cancel()
    task = nil
    session = nil
    images.removeAll()
    scanning = false
    rows = []
    searchIndex.reset()
    revision = nil
    loading = false
    message = ""
  }

  func refresh() {
    reset()
    guard !suspended else { return }
    guard allowed else { message = "请先检查分组存档"; return }
    let services = injected ?? Services.live()
    session = services
    revision = source.barLibrary.revision
    let token = generation
    let plan = rules
    func publicApps() -> [Target] {
      services.apps().filter {
        $0.pid > 0 && !$0.bundle.isEmpty && plan.section($0.bundle) != .privateItems
      }
    }
    let apps = publicApps()
    guard services.access() == .controls else {
      populate(apps.filter { plan.contains($0.bundle) }, rules: plan)
      return
    }
    // A single owner may expand to several pages of icons. Clamp the visible
    // fallback in BarStripPage without committing its temporary page count.
    rows = plan.sortedLive(apps.filter { plan.contains($0.bundle) })
    scanning = true
    loading = true
    task = Task { [weak self] in
      let found = await services.scan(apps)
      guard !Task.isCancelled, let self, generation == token else { return }
      scanning = false
      loading = false
      guard allowed, revision == source.barLibrary.revision else { reset(); return }
      // Replace exited owners with fresh app entries, never with their old icon actions.
      let live = publicApps().filter { services.valid($0) }
      let owners = Set(live.map(BarRecovery.Owner.init))
      let icons = services.access() == .controls ? found.filter { icon in
        !icon.appOnly && owners.contains(BarRecovery.Owner(icon))
      } : []
      populate(icons + live.filter { plan.contains($0.bundle) }, rules: plan)
    }
  }

  private func populate(_ candidates: [Target], rules: BarRules) {
    rows = rules.sortedLive(candidates)
    let current = page
    section = current.section
    if anchor / capacity != current.page || anchor % capacity >= current.items.count {
      anchor = current.page * capacity
    }
  }

  func choose(_ group: BarSection) {
    guard page.sections.contains(group) else { return }
    cursor = nil
    section = group
    anchor = 0
    message = ""
  }

  func turn(_ delta: Int) {
    cursor = nil
    let current = page
    anchor = min(current.pages - 1, max(0, current.page + delta.signum())) * capacity
    message = ""
  }

  func togglePin() {
    pinned.toggle()
    panel?.collectionBehavior = behavior
  }

  private var behavior: NSWindow.CollectionBehavior {
    pinned ? [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle] : [.fullScreenAuxiliary, .ignoresCycle]
  }

  func open(_ row: Target, application: Bool) {
    guard !suspended, !loading || scanning, let services = session,
      let entry = page.items.first(where: { $0.id == row.id }), services.valid(entry)
    else { message = "项目已变化，请刷新"; return }
    if scanning {
      // The provisional list contains only apps. Activation is synchronous,
      // so it need not replace the scan task or invalidate its results.
      guard entry.appOnly else { return }
      message = ""
      if !services.activate(entry) { message = "应用未响应，请刷新" }
      else if !pinned { close() }
      return
    }
    let token = generation
    loading = true
    message = ""
    task = Task { [weak self] in
      guard let self, !Task.isCancelled, token == generation else { return }
      defer { if token == generation { loading = false } }
      guard page.items.contains(where: { $0.id == entry.id }), services.valid(entry)
      else { message = "项目已变化，请刷新"; return }
      let success: Bool
      if application || entry.appOnly {
        success = services.activate(entry)
      } else {
        guard services.access() == .controls else {
          refresh()
          message = "权限已变化，请重新选择应用"
          return
        }
        success = await services.press(entry)
      }
      guard !Task.isCancelled, token == generation else { return }
      if !success { message = application || entry.appOnly ? "应用未响应，请刷新" : "无法点按，右键可打开应用" }
      else if !pinned { close() }
    }
  }

  func wait() async { await task?.value }

  func manage() {
    close()
    showManagement()
  }

  func close() {
    query = ""
    cursor = nil
    searchFocus = nil
    reset()
    suspended = false
    visible = false
    collapsedOnly = false
    showCaption = false
    pinned = false
    anchor = 0
    section = .ordinary
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
    availableFrame = nil
  }

  func changed() {
    guard !suspended, visible || session != nil || delayed != nil else { return }
    if revision != source.barLibrary.revision { reset() }
    delayed?.cancel()
    delayed = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
      guard !Task.isCancelled, let self, !suspended else { return }
      refresh()
    }
  }

  func captureChanged(_ busy: Bool) {
    guard visible || session != nil || suspended, busy != suspended else { return }
    guard pinned else { close(); return }
    suspended = busy
    if busy {
      panel?.orderOut(nil)
      reset()
    } else {
      refresh()
      panel?.orderFrontRegardless()
    }
  }

  func setSpacing(_ value: BarStripSpacing) {
    guard spacing != value else { return }
    spacing = value
    value.save(defaults)
    if let screen = panel?.screen?.visibleFrame ?? availableFrame {
      reflow(in: screen)
    }
  }

  func reflow(in screen: CGRect) {
    availableFrame = screen
    capacity = spacing.capacity(available: screen.width)
    guard let panel else { return }
    let previous = panel.frame
    panel.setFrame(spacing.frame(in: screen, centerX: previous.midX, top: previous.maxY, height: height, preferredWidth: width, ribbon: collapsedOnly),
      display: true)
  }

  func present(reduced: Bool, collapsedOnly: Bool = false, anchor: CGRect? = nil) {
    guard !visible else { return }
    let mouse = NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
      ?? NSScreen.main else { return }
    self.collapsedOnly = collapsedOnly
    let frame = screen.visibleFrame
    reflow(in: frame)
    let x = anchor.flatMap { screen.frame.intersects($0) ? $0.midX : nil } ?? mouse.x
    let bounds = spacing.frame(in: frame, centerX: x, top: frame.maxY, height: height, preferredWidth: width, ribbon: collapsedOnly)
    let window = Popup(contentRect: bounds,
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    if collapsedOnly {
      window.stripCommand = { [weak self] key in
        guard let self else { return false }
        switch key {
        case "f": beginSearch(reduced: reduced)
        case "r": if !loading { refresh() }
        case "p": togglePin()
        default: return false
        }
        return true
      }
    }
    window.navigateResults = { [weak self] step in
      guard let self, searchFocus != nil else { return }
      navigate(step)
    }
    window.dismissAction = { [weak self] in self?.close() }
    window.isFloatingPanel = true
    window.hidesOnDeactivate = false
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.level = .floating
    window.hasShadow = true
    window.isMovableByWindowBackground = true
    window.collectionBehavior = behavior
    let content = NSHostingView(rootView: BarStripCard(strip: self).environment(\.clayQuiet, reduced))
    // The panel owns the frame, including changes made while a menu is tracking.
    content.sizingOptions = []
    window.contentView = content
    window.setFrameOrigin(bounds.origin)
    panel = window
    visible = true
    refresh()
    window.makeKeyAndOrderFront(nil)
  }

  #if PREVIEW_FIXTURES
    private var symbols: [UUID: String] = [:]
    func preview(apps: Bool, collapsed: Bool = false) {
      collapsedOnly = collapsed
      let names = ["日历", "邮件", "设计工具", "文件", "音乐", "备忘录", "照片", "天气", "时钟", "地图"]
      let icons = ["calendar", "envelope.fill", "paintpalette.fill", "folder.fill", "music.note",
        "note.text", "photo.fill", "cloud.sun.fill", "clock", "map"]
      let samples = names.enumerated().map { i, name in
        Target(pid: 1, name: name, detail: "", appOnly: apps || i % 3 == 1, bundle: "sample.\(i)")
      }
      var profiles = BarProfiles()
      profiles.add(name: "示例", rules: BarRules(["arrOfNormalHidden": samples.prefix(9).map {
        $0.name + " >>> " + $0.bundle
      }]))
      source.installLayouts(profiles)
      revision = source.barLibrary.revision
      rows = samples
      symbols = Dictionary(uniqueKeysWithValues: zip(samples.map(\.id), icons))
      if collapsed && apps { symbols.removeAll() }
      pinned = !apps && !collapsed
    }
  #endif
}
