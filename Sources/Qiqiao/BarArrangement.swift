import SwiftUI

extension Model {
  // Only a direct edit can start controlling the system bar. Never activate
  // a restored/imported layout just because the catalog finished loading.
  func applyBarGroups() {
    guard divider.compact, !AppEnvironment.sandboxed,
      ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27,
      divider.mode != .collapsed, !catalog.loading, !catalog.barStorage.blocksList,
      let rules = catalog.barLibrary.layouts.selected?.rules,
      BarVisibilityPlan(running: [], hidden: rules.normal + rules.hidden,
        owner: Bundle.main.bundleIdentifier ?? "", always: rules.always) != nil else { return }
    if !divider.applicationMode { divider.applicationMode = true }
    if divider.mode == .off { divider.start() }
    guard divider.mode == .expanded else { return }
    divider.collapseIfExpanded()
    if divider.mode == .collapsed && statusClick == .menu {
      useBarPopover = false
      clickForBar = true
    }
  }

  func loadBarArrangement(force: Bool = false) {
    guard configuring, tab == .bar, query.isEmpty, !catalog.barStorage.blocksList,
      force || !catalog.isBar
    else { return }
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot") {
        let rules = BarRules([
          "arrOfAlwaysDisplay": ["日历 >>> calendar", "设计工具 >>> demo"],
          "arrOfNormalHidden": ["音乐 >>> music", "云盘 >>> drive", "邮件 >>> mail"],
          "arrOfForEverHidden": ["专注 >>> quiet"],
        ])
        let rows = ["日历", "设计工具", "音乐", "云盘", "邮件", "专注"].enumerated().map { i, name in
          Target(
            pid: getpid(), name: name, detail: "", appOnly: true,
            bundle: ["calendar", "demo", "music", "drive", "mail", "quiet"][i])
        }
        if catalog.barLibrary.layouts.selected == nil {
          catalog.barLibrary.change { _ = $0.add(name: "工作", rules: rules) }
        }
        catalog.applyRules(catalog.barLibrary.layouts.selected?.rules ?? rules)
        catalog.refreshBar(apps: { rows }, authorization: { .sandbox }) { _ in [] }
        return
      }
    #endif
    catalog.refresh(bar: true)
  }
}

enum BarGroupAction: String {
  case reveal = "展开收起组"
  case collapse = "按分组收起"
  case restore = "显示全部并保持"

  static func available(mode: DividerMode, normal: Bool, hidden: Bool,
                        hidingPrivate: Bool, seconds: Int, willAutoCollapse: Bool) -> [Self] {
    switch mode {
    case .off: return []
    case .collapsed:
      guard normal else { return [.restore] }
      return hidingPrivate || seconds > 0 ? [.reveal, .restore] : [.reveal]
    case .expanded:
      if hidingPrivate { return normal ? [.collapse, .restore] : [.restore] }
      guard normal || hidden else { return [] }
      return willAutoCollapse ? [.collapse, .restore] : [.collapse]
    }
  }
}

struct BarArrangement: View {
  let model: Model
  @State private var lanes: [BarSection: CGRect] = [:]
  @State private var drag: Drag?
  @State private var choosing: UUID?
  private struct Drag {
    let id: UUID
    let location: CGPoint
  }
  private func destination(_ point: CGPoint) -> BarSection? {
    BarSection.allCases.first { lanes[$0]?.contains(point) == true }
  }
  private var hover: BarSection? { drag.flatMap { destination($0.location) } }
  private func canHide(_ bundles: [String]) -> Bool {
    BarVisibilityPlan(running: [], hidden: bundles,
      owner: Bundle.main.bundleIdentifier ?? "", always: c.rules.always) != nil
  }

  private var hasTargets: Bool { canHide(c.rules.normal + c.rules.hidden) }

  private var c: Catalog { model.catalog }
  private var supportsGroups: Bool {
    model.divider.compact && !AppEnvironment.sandboxed
      && ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27
  }

  // A collapsed app can lose its AX item. Keep its saved rule editable without
  // treating a running process as evidence that a menu extra exists.
  private var entries: [Target] {
    guard c.isBar else { return [] }
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot") {
        let symbols = ["calendar": "calendar", "demo": "pencil.tip", "music": "music.note", "drive": "cloud", "mail": "envelope", "quiet": "moon.fill"]
        return c.listedBarRows.map { row in
          var sample = row
          sample.systemSymbol = symbols[row.bundle]
          return sample
        }
      }
    #endif
    if c.loading, c.trusted, !c.pendingArrangement.isEmpty {
      return c.pendingArrangement.filter { !$0.bundle.isEmpty }
    }
    return c.rows.filter { row in
      !row.bundle.isEmpty && (row.appOnly ? c.rules.contains(row.bundle) : c.trusted && row.pid > 0)
    }
  }

  private var summary: String {
    let divider = model.divider
    if !divider.compact { return "系统栏按分隔符位置收展 · ⌘ 拖动系统图标" }
    if !supportsGroups { return "分组仅用于七巧浮条和列表，系统栏不变" }
    if !hasTargets && (!c.rules.normal.isEmpty || !c.rules.hidden.isEmpty) {
      return "系统图标和七巧自身仅能在列表中分组"
    }
    if !divider.applicationMode || divider.mode == .off {
      return hasTargets ? "系统栏未收起 · 拖动第三方图标即可生效" : "拖入「收起」或「始终隐藏」即可生效"
    }
    if !hasTargets { return "把应用拖到下方分组即可收起" }
    if !canHide(c.rules.normal) && divider.hidingPrivate { return "已隐藏「始终隐藏」组" }
    if divider.mode == .collapsed { return "已按分组收起" }
    return divider.hidingPrivate ? "已展开「收起」组" : "已展开"
  }

  var body: some View {
    @Bindable var catalog = c
    let items = entries
    if c.barStorage.blocksList {
      BarStorageRecovery(catalog: c)
    } else {
      WorkspaceGroup("图标分组") {
        if c.access == .needsPermission {
          StudioRow("需要辅助功能权限才能识别图标") { AccessibilitySettingsButton() }
        }
        if let message = model.divider.recovery {
          Text(message).foregroundStyle(Color.studioAccent)
        }
        HStack {
          Text(summary).foregroundStyle(Color.studioDetail).lineLimit(2)
          Spacer()
          if supportsGroups {
            let divider = model.divider
            let actions = BarGroupAction.available(mode: divider.mode, normal: canHide(c.rules.normal),
              hidden: canHide(c.rules.hidden), hidingPrivate: divider.hidingPrivate, seconds: divider.seconds,
              willAutoCollapse: divider.willAutoCollapse)
            ForEach(actions, id: \.self) { action in
              let label = action == .reveal && divider.seconds > 0 ? "展开收起组 \(divider.seconds) 秒"
                : action == .restore && divider.willAutoCollapse && !divider.hidingPrivate ? "保持展开" : action.rawValue
              Button(label) {
                if action == .restore { model.recoverBar() }
                else if action == .collapse { divider.collapseIfExpanded() }
                else if divider.mode == .collapsed { divider.expand() }
              }
              .panelHint(action == .restore ? "同时显示「始终隐藏」组，本次不自动收起" :
                action == .reveal && divider.seconds > 0 ? "展开后 \(divider.seconds) 秒自动收起" : action.rawValue)
            }
          } else if model.divider.mode != .off {
            Button("显示全部并保持") { model.recoverBar() }
            TargetBrowser(model: model, filter: $catalog.barQuery).divider
          }
        }
        ForEach(BarSection.allCases, id: \.self) { section in
          lane(section, items: items.filter { c.rules.section($0.bundle) == section })
        }
        HStack {
          if c.loading { ProgressView().controlSize(.small) }
          Text(c.trusted ? "拖动或点按换组 · 系统图标不会移动" : "仅显示已保存的分组规则")
            .font(.callout).foregroundStyle(Color.studioDetail)
          Spacer()
          if c.barLibrary.canUndo {
            Button("撤销上次修改") {
              c.barLibrary.undo()
              c.reloadLayout()
              c.barQuery = ""
            }.disabled(c.loading || c.barStorage.busy)
          }
          BarSaveMenu(catalog: c)
          BarLibraryMenu(model: model, filter: $catalog.barQuery)
        }
      }
      .coordinateSpace(name: "bar-lanes")
      .overlay(alignment: .topLeading) {
        if let drag, let row = items.first(where: { $0.id == drag.id }) {
          Text(row.name).lineLimit(1).padding(7).background(.regularMaterial, in: Capsule())
            .position(x: drag.location.x, y: drag.location.y - 22)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
      }
      .onAppear { model.loadBarArrangement() }
      .onDisappear { drag = nil; choosing = nil }

      HStack(spacing: 12) {
        Text("左击七巧").font(WorkspaceType.row)
        Spacer()
        if !model.clickForBar && model.statusClick != .menu {
          Text("当前 · " + model.statusClick.title).foregroundStyle(Color.studioDetail)
        }
        if !model.divider.compact || supportsGroups { modeButton(.inline) }
        modeButton(.strip)
        modeButton(.menu)
      }

      if model.divider.mode != .off {
        WorkspaceGroup("菜单栏偏好") {
          automaticOptions
        }
      }
    }
  }

  @ViewBuilder private var automaticOptions: some View {
    @Bindable var divider = model.divider
    let times = DividerPreferences.delays
    Text("展开后自动收起").fontWeight(.medium)
    StudioScale(
      name: "展开后自动收起", labels: times.map { $0 == 0 ? "关闭" : "\($0) 秒" },
      index: Binding(
        get: { times.firstIndex(of: divider.seconds) ?? 0 },
        set: { divider.seconds = times[$0] }))
    if !divider.compact {
      Divider()
      StudioRow("启动七巧时收起图标") {
        Toggle("启动七巧时收起图标", isOn: $divider.collapseAtLaunch).labelsHidden()
          .disabled(divider.mode == .off)
      }
    }
  }

  private enum ClickChoice { case inline, strip, menu }

  private func modeButton(_ choice: ClickChoice) -> some View {
    let popup = choice == .strip
    let menu = choice == .menu
    let active = menu ? model.statusClick == .menu
      : model.clickForBar && model.presentsBarStrip == popup && (popup || model.divider.mode != .off)
    let title = menu ? "快捷菜单" : popup ? "在浮条展开" : "在菜单栏展开"
    let symbol = menu ? "list.bullet" : popup ? "rectangle.bottomthird.inset.filled" : "arrow.left.and.right"
    return Button {
      if menu {
        model.barStrip.close()
        model.statusClick = .menu
        return
      }
      let divider = model.divider
      if !popup && divider.mode == .off {
        if supportsGroups && !divider.applicationMode { divider.applicationMode = true }
        divider.start()
        guard divider.mode != .off else { return }
      }
      model.useBarPopover = popup
      model.clickForBar = true
      if !popup && !active { model.applyBarGroups() }
    } label: {
      Label(title, systemImage: active ? "checkmark.circle.fill" : symbol)
        .font(.body.weight(.medium)).padding(.horizontal, 14).frame(height: 32)
        .foregroundStyle(active ? Color.studioAccent : Color.studioInk)
        .background((active ? Color.foldOrange : Color.studioDetail).opacity(active ? 0.12 : 0.07), in: Capsule())
        .contentShape(Capsule())
    }.buttonStyle(.plain)
      .panelHint(menu ? "左击打开唤醒与设置菜单，保留图标分组" : popup ? "在菜单栏下方显示收起的图标，再点一次关闭浮条" : (supportsGroups ? "在菜单栏展开收起的图标，再点一次收起。⌥ 点七巧可找回全部图标" : "添加分隔符，按住 ⌘ 拖动图标分组"))
      .accessibilityAddTraits(active ? .isSelected : [])
  }

  private func lane(_ section: BarSection, items: [Target]) -> some View {
    let grouped = Dictionary(grouping: items) { $0.bundle.lowercased() }
    let rows = items.filter { grouped[$0.bundle.lowercased()]?.first?.id == $0.id }
    let revision = c.barLibrary.revision
    return HStack(spacing: 10) {
      Label(
        section.rawValue,
        systemImage: section == .always
          ? "pin" : section == .ordinary ? "chevron.left.2" : "eye.slash"
      )
      .font(.system(size: 13, weight: .medium)).frame(width: 94, alignment: .leading)
      if hover == section && rows.isEmpty {
        Image(systemName: "plus").foregroundStyle(Color.studioAccent)
          .frame(width: 32, height: 32)
          .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.studioAccent, style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
          .accessibilityHidden(true)
      }
      if rows.isEmpty {
        Text(c.loading ? "正在查找…" : "暂无应用").foregroundStyle(Color.studioDetail)
        Spacer()
      } else {
        ScrollView(.horizontal) {
          LazyHStack(spacing: 7) {
            ForEach(rows) { row in
              let count = grouped[row.bundle.lowercased()]?.count ?? 1
              let choices = BarEntryChoices(model: model, row: row,
                filter: Binding(get: { c.barQuery }, set: { c.barQuery = $0 }), allowRemoval: true)
              Group {
                HStack(spacing: 4) {
                  if let symbol = row.systemSymbol {
                    ForEach((grouped[row.bundle.lowercased()] ?? []).prefix(4)) { entry in
                      Image(systemName: entry.systemSymbol ?? symbol).help(entry.name)
                    }
                  } else if let icon = c.groupIcons.icon(for: row) {
                    Image(nsImage: icon).resizable().scaledToFit().frame(width: 20, height: 20)
                      .accessibilityHidden(true)
                  } else if !row.appOnly || c.loading || (!c.trusted && row.pid != 0) {
                    Image(systemName: "app").frame(width: 20, height: 20).accessibilityHidden(true)
                  }
                  if row.appOnly && !c.loading && (c.trusted || row.pid == 0) {
                    Image(systemName: "questionmark.circle").accessibilityLabel("未检测到图标")
                  }
                  Text(row.name).lineLimit(1).frame(maxWidth: 112)
                  if count > 1 { Text("×\(count)").monospacedDigit() }
                }.padding(.horizontal, 7).frame(height: 34)
                  .contentShape(Rectangle())
              }
              .fixedSize()
              .opacity(drag?.id == row.id ? 0.45 : 1)
              .accessibilityElement(children: .combine)
              .accessibilityAddTraits(.isButton)
              .accessibilityAction { choosing = row.id }
              .overlay {
                GeometryReader { proxy in
                  let origin = proxy.frame(in: .named("bar-lanes")).origin
                  BarChipInput(bundle: row.bundle, click: { choosing = row.id }, track: { point, ended in
                    let location = CGPoint(x: origin.x + point.x, y: origin.y + point.y)
                    if !ended {
                      drag = Drag(id: row.id, location: location)
                      return
                    }
                    defer { drag = nil }
                    guard drag?.id == row.id, revision == c.barLibrary.revision,
                      let target = destination(location), target != section,
                      !c.loading, !c.barStorage.busy else { return }
                    choices.edit(target, revision: revision) {
                      try $0.moving(bundle: row.bundle, name: row.name, to: target)
                    }
                  }, cancel: { if drag?.id == row.id { drag = nil } })
                }
              }
              .popover(isPresented: Binding(get: { choosing == row.id }, set: { if !$0 { choosing = nil } })) {
                VStack(alignment: .leading, spacing: 6) {
                  Text(row.name).font(.headline)
                  ForEach(BarSection.allCases, id: \.self) { target in
                    Button(target.rawValue) {
                      choosing = nil
                      choices.edit(target, revision: revision) {
                        try $0.moving(bundle: row.bundle, name: row.name, to: target)
                      }
                    }.disabled(target == section && c.rules.contains(row.bundle))
                  }
                }.padding(12)
              }
              .contextMenu { choices }
              .disabled(c.loading).allowsHitTesting(!c.loading)
              .panelHint(row.name + (row.appOnly ? " · 已保存规则，图标未确认" : " · 同一应用的图标一起换组"))
            }
          }
        }.frame(height: 44)
      }
    }.padding(.horizontal, 12).frame(height: 54)
      .background(
        (hover == section ? Color.foldOrange : Color.studioDetail)
          .opacity(hover == section ? 0.16 : 0.065), in: RoundedRectangle(cornerRadius: 9)
      )
      .contentShape(Rectangle())
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("bar-lanes")) } action: {
        lanes[section] = $0
      }
  }
}

// A menu consumes mouseDown before SwiftUI can start a drag. Track the initial
// press through mouseUp, even when it leaves the horizontal scroll view.
private struct BarChipInput: NSViewRepresentable {
  let bundle: String
  let click: () -> Void
  let track: (CGPoint, Bool) -> Void
  let cancel: () -> Void

  func makeNSView(context: Context) -> Chip { Chip() }
  func updateNSView(_ view: Chip, context: Context) { view.actions = self }

  final class Chip: NSView {
    override var isFlipped: Bool { true }
    var actions: BarChipInput?
    private var pressed: BarChipInput?
    private var start = CGPoint.zero
    private var moved = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
      pressed = actions
      start = event.locationInWindow
      moved = false
    }
    override func mouseDragged(with event: NSEvent) {
      let p = event.locationInWindow
      guard moved || hypot(p.x - start.x, p.y - start.y) >= 4 else { return }
      moved = true
      pressed?.track(convert(p, from: nil), false)
    }
    override func mouseUp(with event: NSEvent) {
      let input = pressed
      pressed = nil
      let p = convert(event.locationInWindow, from: nil)
      if moved { input?.track(p, true) }
      else if bounds.contains(p) { input?.click() }
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if newWindow == nil {
        let previous = pressed
        pressed = nil
        if moved { DispatchQueue.main.async { previous?.cancel() } }
      }
      super.viewWillMove(toWindow: newWindow)
    }
  }
}

#if PREVIEW_FIXTURES
  extension BarArrangement {
    static func exerciseDrag(_ panel: NSWindow, model: Model) async -> Bool {
      func center(_ view: NSView, _ bundle: String) -> CGPoint? {
        if let chip = view as? BarChipInput.Chip, chip.actions?.bundle == bundle {
          return chip.convert(CGPoint(x: chip.bounds.midX, y: chip.bounds.midY), to: nil)
        }
        for child in view.subviews {
          if let point = center(child, bundle) { return point }
        }
        return nil
      }
      panel.makeKeyAndOrderFront(nil)
      try? await Task.sleep(for: .milliseconds(450))
      guard let view = panel.contentView, let start = center(view, "calendar"),
        let end = center(view, "music"), model.catalog.rules.section("calendar") == .always
      else { return false }
      let ids = model.catalog.rows.map(\.id)
      for i in 0...16 {
        let t = CGFloat(i) / 16
        let point = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
        guard let event = NSEvent.mouseEvent(
          with: i == 0 ? .leftMouseDown : i == 16 ? .leftMouseUp : .leftMouseDragged,
          location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: panel.windowNumber, context: nil, eventNumber: i, clickCount: 1, pressure: 1)
        else { return false }
        panel.sendEvent(event)
        try? await Task.sleep(for: .milliseconds(25))
      }
      guard model.catalog.rules.section("calendar") == .ordinary,
        model.catalog.barLibrary.layouts.selected?.rules.section("calendar") == .ordinary,
        model.catalog.rows.map(\.id) == ids, ids.count == 6 else { return false }
      print("workspace bar-drag calendar=ordinary retained=6")
      return true
    }
  }
#endif
