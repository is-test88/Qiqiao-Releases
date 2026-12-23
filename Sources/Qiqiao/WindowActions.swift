import SwiftUI

enum WindowAction: String, Sendable {
  case minimize = "最小化"
  case restore = "恢复窗口"
  case fullScreen = "切换全屏"
  case close = "关闭窗口"
  case hide = "隐藏应用"
  case unhide = "显示应用"
  case quit = "退出应用"
}
struct WindowFilter {
  enum Display: String, CaseIterable {
    case all = "所有屏幕"
    case pointer = "指针所在屏幕"
    case menuBar = "主菜单栏屏幕"
  }
  enum Visibility: String, CaseIterable {
    case all = "包含隐藏应用"
    case visible = "排除隐藏应用"
    case hidden = "仅隐藏应用"
  }
  var pid: pid_t? {
    didSet { bundle = nil }
  }
  private var bundle: String?
  var desktopScope: DesktopScope = .all
  var windowScope: WindowScope
  var alphabetical: Bool
  var display: Display
  var visibility: Visibility
  var restrictionCount: Int {
    [desktopScope != .all, screenOnly, pid != nil, windowScope != .all, visibility != .all]
      .filter { $0 }.count
  }
  var screenOnly: Bool {
    get { display != .all }
    set {
      if !newValue { display = .all } else if display == .all { display = .pointer }
    }
  }

  init(
    pid: pid_t? = nil, windowScope: WindowScope = .all, alphabetical: Bool = false,
    screenOnly: Bool = false, display: Display = .all, visibility: Visibility = .all,
    desktopScope: DesktopScope = .all
  ) {
    self.desktopScope = desktopScope
    self.pid = pid
    self.windowScope = windowScope
    self.alphabetical = alphabetical
    self.display = screenOnly && display == .all ? .pointer : display
    self.visibility = visibility
  }

  mutating func restrict(to row: Target) {
    pid = row.pid
    if !row.bundle.isEmpty { bundle = row.bundle }
  }

  func matchesApp(_ row: Target) -> Bool {
    if let bundle { return row.bundle == bundle }
    return pid == nil || row.pid == pid
  }

  static func applications(in rows: [Target]) -> [Target] {
    var seen = Set<String>()
    return rows.filter { row in
      guard row.pid > 0 else { return false }
      return seen.insert(row.bundle.isEmpty ? "pid:\(row.pid)" : "bundle:" + row.bundle).inserted
    }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  @MainActor func screenFrame() -> CGRect? {
    // AX/CGWindow frames use global Quartz coordinates. AppKit frames are
    // used only for locating the pointer, never for window intersections.
    switch display {
    case .all: return nil
    case .menuBar: return CGDisplayBounds(CGMainDisplayID())
    case .pointer:
      let point = NSEvent.mouseLocation
      guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }),
        let id = screen.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID
      else { return nil }
      return CGDisplayBounds(id)
    }
  }

  func apply(_ rows: [Target], screen: CGRect?) -> [Target] {
    let visible = rows.compactMap { input -> Target? in
      var row = input
      guard matchesApp(row) else { return nil }
      if visibility == .visible && row.hidden || visibility == .hidden && !row.hidden { return nil }
      guard desktopScope.allows(row), windowScope.allows(row) else { return nil }
      if screenOnly {
        guard let screen, !screen.isEmpty, !screen.isInfinite else { return nil }
        func overlaps(_ frame: CGRect) -> Bool {
          !frame.isInfinite && !frame.isEmpty && !screen.intersection(frame).isEmpty
        }
        if row.appOnly {
          let owner = row.pid
          row.surfaces.removeAll { $0.pid != owner || !overlaps($0.bounds) }
          guard !row.surfaces.isEmpty else { return nil }
          row.detail = "本屏 \(row.surfaces.count) 个窗口"
        } else if row.bounds.map(overlaps) != true {
          return nil
        }
      }
      return row
    }
    guard alphabetical else { return visible }
    return visible.sorted { a, b in
      (a.name == b.name
        ? a.detail.localizedStandardCompare(b.detail) : a.name.localizedStandardCompare(b.name))
        == .orderedAscending
    }
  }
}
struct WindowMenu: View {
  let model: Model
  let row: Target
  private var appName: String {
    let name = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? identifier : name
  }

  private var identifier: String {
    row.bundle.isEmpty ? "PID \(row.pid)" : "\(row.bundle) · PID \(row.pid)"
  }

  private var canClose: Bool {
    !row.appOnly && row.hasWindowTitle
      && !row.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private var fullScreenTitle: String {
    guard let fullScreen = row.fullScreen else { return WindowAction.fullScreen.rawValue }
    return fullScreen ? "退出全屏" : "进入全屏"
  }

  private func act(_ action: WindowAction) { model.catalog.action(action, row: row, model: model) }

  private func confirm(_ action: WindowAction) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    switch action {
    case .close:
      guard canClose else { return }
      alert.messageText = "仅关闭「\(row.detail)」窗口？"
      alert.informativeText = "所属应用 · \(appName)（\(identifier)）\n请先保存更改。七巧只请求关闭此窗口。"
    case .quit:
      guard ApplicationQuit.allowed(row) else {
        model.say("应用已变化或正在退出，请刷新")
        return
      }
      alert.messageText = "退出应用「\(appName)」？"
      alert.informativeText =
        "应用标识 · \(identifier)\n退出会影响此应用的全部窗口。请先保存所有更改，避免丢失内容。七巧仅请求正常退出，不会强制退出。"
    default: return
    }
    alert.addButton(withTitle: "取消").keyEquivalent = "\r"
    let proceed = alert.addButton(withTitle: action.rawValue)
    proceed.hasDestructiveAction = true
    proceed.keyEquivalent = ""
    alert.window.level = .floating
    guard alert.runModal() == .alertSecondButtonReturn else { return }
    // The menu can outlive its row during the modal run loop. Never resolve a
    // stale confirmation to the currently selected window or another process.
    guard model.tab == .windows, !model.settings, model.query.isEmpty,
      model.catalog.rows.contains(where: {
        $0.id == row.id && $0.pid == row.pid && $0.bundle == row.bundle && $0.launched == row.launched
          && (action == .quit || ($0.hasWindowTitle && $0.detail == row.detail))
      }),
      action != .quit || ApplicationQuit.allowed(row)
    else {
      model.say("目标已变化，请刷新后重新选择")
      return
    }
    if action == .quit { act(.quit) } else { act(.close) }
  }

  var body: some View {
    Menu {
      if !row.appOnly {
        if model.catalog.trusted {
          Button("查看标签页…") {
            let catalog = model.catalog
            guard !catalog.isBar, catalog.rows.contains(where: { $0.id == row.id }) else { return }
            catalog.tabs.show(row, desktop: catalog.desktop)
          }.accessibilityHint("按组查找此窗口公开的标签页")
        }
        Button(row.minimized ? "恢复窗口" : "最小化") { act(row.minimized ? .restore : .minimize) }
        Button(fullScreenTitle) { act(.fullScreen) }
        if canClose {
          Button("关闭窗口…", role: .destructive) { confirm(.close) }
            .accessibilityHint("只请求关闭此窗口，需要确认")
        } else {
          Button("关闭窗口（无标题，无法核对目标）") {}.disabled(true)
        }
        Divider()
      }
      if model.catalog.filters.pid != nil && model.catalog.filters.matchesApp(row) {
        Button("取消同应用筛选") { model.catalog.filters.pid = nil }
      } else {
        Button("只看此应用") { model.catalog.filters.restrict(to: row) }
      }
      if NSRunningApplication(processIdentifier: row.pid)?.isHidden == true {
        Button("显示应用") { act(.unhide) }
      } else {
        Button("隐藏应用") { act(.hide) }
      }
      if ApplicationQuit.allowed(row) {
        Divider()
        if ApplicationQuit.manualOnly(sandboxed: AppEnvironment.sandboxed) {
          Button("切到应用，确认后自行按 ⌘Q") {
            guard ApplicationQuit.allowed(row) else {
              model.say("应用已变化，请刷新")
              return
            }
            model.catalog.open(row, bar: false, model: model, application: true)
          }.accessibilityHint("只切换到" + appName + "，请核对前台应用并保存后自行退出")
        } else {
          Button("退出应用…", role: .destructive) { confirm(.quit) }
            .accessibilityHint("请求退出" + appName + "，影响全部窗口，需要确认")
        }
      }
    } label: {
      Image(systemName: "ellipsis")
    }.clayMenu().fixedSize()
      .panelHint(row.appOnly ? "应用操作 · " + appName : "窗口与应用操作 · " + appName)
      .accessibilityLabel(row.appOnly ? appName + "的应用操作" : appName + "，" + row.detail + "的窗口与应用操作")
      .accessibilityHint(!row.appOnly && !canClose ? "无窗口标题，无法核对目标，关闭窗口不可用" : identifier)
  }
}

extension Catalog {
  func clearWindowFilters() {
    let rescan = filters.desktopScope != .all || filters.screenOnly
    filters = WindowFilter(alphabetical: filters.alphabetical)
    if rescan { refresh(bar: false) }
  }
}

struct WindowFilterMenu: View {
  @Bindable var catalog: Catalog

  private var title: String {
    let filter = catalog.filters
    let active = filter.restrictionCount
    if active > 1 { return "已筛选 · \(active)" }
    if filter.desktopScope != .all { return filter.desktopScope.label }
    if filter.pid != nil { return "同一应用" }
    if filter.screenOnly { return filter.display.rawValue }
    if filter.windowScope != .all { return filter.windowScope.label }
    if filter.visibility != .all { return filter.visibility.rawValue }
    return catalog.trusted ? "窗口范围" : "应用范围"
  }

  var body: some View {
    Menu(title) {
      Menu("屏幕位置 · " + catalog.filters.desktopScope.label) {
        Picker("屏幕位置", selection: Binding(
          get: { catalog.filters.desktopScope },
          set: { scope in
            guard scope != catalog.filters.desktopScope else { return }
            catalog.filters.desktopScope = scope
            catalog.refresh(bar: false)
          })
        ) {
          ForEach(DesktopScope.allCases, id: \.self) { Text($0.label).tag($0) }
        }.pickerStyle(.inline)
        Text("屏外也包括最小化或隐藏的窗口")
        if !catalog.trusted { Text("应用有一个窗口在屏就算在屏。「仅屏外」和「位置未知」会查找所有屏幕。") }
      }
      Picker(
        "屏幕",
        selection: Binding(
          get: { catalog.filters.display },
          set: { scope in
            guard scope != catalog.filters.display else { return }
            if !catalog.trusted && scope != .all && catalog.filters.desktopScope != .onScreen {
              catalog.filters.desktopScope = .all
            }
            catalog.filters.display = scope
            catalog.refresh(bar: false)
          })
      ) {
        ForEach(WindowFilter.Display.allCases, id: \.self) { Text($0.rawValue) }
      }.pickerStyle(.inline)
      Divider()
      Picker("隐藏状态", selection: $catalog.filters.visibility) {
        ForEach(WindowFilter.Visibility.allCases, id: \.self) { Text($0.rawValue) }
      }.pickerStyle(.inline)
      Menu("按应用筛选") {
        Button("全部应用") { catalog.filters.pid = nil }
        Divider()
        let apps = WindowFilter.applications(in: catalog.rows)
        let byName = Dictionary(grouping: apps, by: \.name)
        ForEach(apps) { app in
          let identifier = app.bundle.isEmpty ? "PID \(app.pid)" : app.bundle
          let name = byName[app.name]?.count == 1 ? app.name : "\(app.name) · \(identifier)"
          Button {
            catalog.filters.restrict(to: app)
          } label: {
            if catalog.filters.pid != nil && catalog.filters.matchesApp(app) {
              Label(name, systemImage: "checkmark")
            } else {
              Text(name)
            }
          }
        }
      }
      if catalog.trusted {
        Picker("窗口状态", selection: $catalog.filters.windowScope) {
          ForEach(WindowScope.allCases, id: \.self) { Text($0.label).tag($0) }
        }
      }
      Toggle("按名称排列", isOn: $catalog.filters.alphabetical)
      Button("显示全部") { catalog.clearWindowFilters() }
      Divider()
      CycleOrderMenu()
    }.clayMenu().fixedSize().panelHint("仅筛选当前列表。要调整 ⌥ Tab，请打开切换设置。")
  }
}
