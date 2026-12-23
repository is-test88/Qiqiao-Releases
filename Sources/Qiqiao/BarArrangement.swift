import SwiftUI

extension Model {
  func loadBarArrangement(force: Bool = false) {
    guard configuring, tab == .bar, query.isEmpty, !catalog.barStorage.blocksList,
      force || !catalog.isBar
    else { return }
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot") {
        let overflow = CommandLine.arguments.contains("--bar-overflow")
        let more = overflow ? (1...16).map { "应用\($0) >>> test.\($0)" } : []
        let rules = BarRules([
          "arrOfAlwaysDisplay": ["日历 >>> calendar", "设计工具 >>> demo"] + more,
          "arrOfNormalHidden": ["音乐 >>> music", "云盘 >>> drive", "邮件 >>> mail"],
          "arrOfForEverHidden": ["专注 >>> quiet"],
        ])
        var rows = ["日历", "设计工具", "音乐", "云盘", "邮件", "专注"].enumerated().map { i, name in
          Target(
            pid: getpid(), name: name, detail: "", appOnly: true,
            bundle: ["calendar", "demo", "music", "drive", "mail", "quiet"][i])
        }
        if overflow {
          rows += (1...16).map { Target(pid: getpid(), name: "应用\($0)", detail: "", appOnly: true, bundle: "test.\($0)") }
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
  @State private var chips: [UUID: CGRect] = [:]
  @State private var drag: Drag?
  @State private var choosing: UUID?
  @State private var edited: UUID?
  private struct Drag {
    let id: UUID
    let location: CGPoint
    let insertion: Insertion?
  }
  private struct Insertion {
    let section: BarSection
    let peers: [Target]
    let next: Target?
    let marker: CGPoint?
  }
  // Preview and commit use the same slot, skipping duplicate and fixed system items.
  private func insertion(for row: Target, at point: CGPoint) -> Insertion? {
    guard let section = destination(point), let lane = lanes[section],
      !BarRules.isOwner(row.bundle) || section == .always, !c.loading, !c.barStorage.busy
    else { return nil }
    var seen = Set([row.bundle.lowercased()])
    let peers = entries.filter {
      let key = $0.bundle.lowercased()
      return sectionOf($0) == section && !key.hasPrefix("com.apple.") && seen.insert(key).inserted
    }
    guard peers.allSatisfy({ chips[$0.id] != nil }) else { return nil }
    let next = peers.first { peer in
      guard let x = chips[peer.id]?.midX else { return false }
      return point.x < x || (point.x == x && (chips[row.id]?.midX ?? point.x) > x)
    }
    let anchor = next ?? peers.last
    let marker = anchor.flatMap { chips[$0.id] }.map { frame in
      let x = next == nil ? frame.maxX + 3.5 : frame.minX - 3.5
      return CGPoint(x: min(lane.maxX - 12, max(lane.minX + 116, x)), y: frame.midY)
    }
    let fixedOnly = peers.isEmpty && section == .always && sectionOf(row) != .always
    let start = CGPoint(x: lane.minX + 116, y: lane.midY)
    return Insertion(section: section, peers: peers, next: next, marker: fixedOnly ? start : marker)
  }
  private func destination(_ point: CGPoint) -> BarSection? {
    BarSection.allCases.first { lanes[$0]?.contains(point) == true }
  }
  private var insertionLine: some View {
    Capsule().fill(Color.studioAccent).frame(width: 3, height: 32)
      .overlay(alignment: .top) { Circle().fill(Color.studioAccent).frame(width: 7, height: 7).offset(y: -2) }
      .allowsHitTesting(false).accessibilityHidden(true)
  }
  private func canHide(_ bundles: [String]) -> Bool {
    BarVisibilityPlan(running: c.arrangementRows.map(\.bundle), hidden: bundles,
      owner: Bundle.main.bundleIdentifier ?? "", always: c.rules.always)?.hasTargets == true
  }

  private var hasTargets: Bool { canHide(c.rules.normal + c.rules.hidden) }

  @Environment(\.featureVisit) private var visit
  private var c: Catalog { model.catalog }
  private var supportsGroups: Bool {
    model.divider.compact && model.divider.canChooseInline
  }

  // A collapsed app can lose its AX item. Keep its saved rule editable without
  // treating a running process as evidence that a menu extra exists.
  private var entries: [Target] {
    var anchor = c.barAnchor
    anchor.bounds = model.divider.anchor?.button?.window?.frame
    let live = scanned.filter {
      $0.bundle.lowercased() != anchor.bundle.lowercased()
        && !($0.appOnly && $0.bundle.lowercased().hasPrefix("com.apple."))
    }
    return c.rules.sortedLive((live + [anchor]).sorted {
      ($0.bounds?.midX ?? .infinity) < ($1.bounds?.midX ?? .infinity)
    })
  }

  private func sectionOf(_ row: Target) -> BarSection {
    BarRules.isOwner(row.bundle) || row.bundle.lowercased().hasPrefix("com.apple.") ? .always : c.rules.section(row.bundle)
  }

  private var scanned: [Target] {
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
    return c.arrangementRows
  }

  private var summary: String {
    let divider = model.divider
    if divider.arranging { return "正在排列，移动鼠标可停止" }
    if AppEnvironment.sandboxed { return "分组只影响七巧浮条和列表" }
    if !divider.compact { return "拖动图标调整分组" }
    if !supportsGroups { return "分组只影响七巧浮条和列表" }
    if !divider.applicationMode || divider.mode == .off {
      return hasTargets ? "拖动应用图标调整分组" : "把想收起的图标拖到下方分组"
    }
    if !hasTargets { return "把应用拖到下方分组即可收起" }
    if !canHide(c.rules.normal) && divider.hidingPrivate { return "已隐藏「始终隐藏」组" }
    if divider.mode == .collapsed { return "已收起" }
    return divider.hidingPrivate ? "已展开「收起」组" : "已展开"
  }

  var body: some View {
    @Bindable var catalog = c
    let items = entries
    if c.barStorage.blocksList {
      BarStorageRecovery(catalog: c)
    } else {
      WorkspaceGroup("图标分组", target: .groups) {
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
                divider.cancelArrangement()
                if action == .restore {
                  model.recoverBar()
                }
                else if action == .collapse { divider.collapseIfExpanded() }
                else if divider.mode == .collapsed { divider.abandonResume(); divider.expand() }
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
          lane(section, items: items.filter { sectionOf($0) == section })
        }
        HStack {
          if c.loading { ProgressView().controlSize(.small) }
          if let edited, c.barLibrary.revision == edited, c.barLibrary.canUndo {
            Button("撤销换组或排序", systemImage: "arrow.uturn.backward") { model.undoBarEdit(edited) }
              .disabled(c.loading || model.divider.arranging || c.choosingBarFile)
              .panelHint("撤销刚才的分组更改")
          } else {
            Text(c.trusted ? "拖动或点按应用换组，系统图标除外" : "拖动或点按应用即可换组")
              .font(.callout).foregroundStyle(Color.studioDetail)
          }
          Spacer()
          Button("找回图标", systemImage: "magnifyingglass") { model.runFromPreferences(.findBar) }
            .panelHint("按名称查找菜单栏图标，不更改分组")
          BarLayoutMenu(model: model)
          BarSaveMenu(catalog: c)
          if model.divider.arranging { ProgressView().controlSize(.small).accessibilityLabel("正在排列图标") }
        }
      }
      .coordinateSpace(name: "bar-lanes")
      .overlay(alignment: .topLeading) {
        if let drag, let row = items.first(where: { $0.id == drag.id }) {
          if let marker = drag.insertion?.marker {
            insertionLine.position(marker)
          }
          HStack(spacing: 5) {
            Text(row.name).lineLimit(1).frame(maxWidth: 92).fixedSize(horizontal: false, vertical: true)
            if let slot = drag.insertion {
              Image(systemName: "arrow.right").font(.caption)
              Text(slot.section.rawValue).fontWeight(.semibold).foregroundStyle(Color.studioAccent)
            } else {
              Text(BarRules.isOwner(row.bundle) ? "仅限本行" : "松开取消").foregroundStyle(Color.studioDetail)
            }
          }.font(.callout).padding(.horizontal, 10).padding(.vertical, 7).fixedSize()
            .background(.regularMaterial, in: Capsule())
            .position(x: min(max(112, drag.location.x), max(112, (lanes[.always]?.maxX ?? 540) - 110)),
                      y: drag.location.y - 39)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
      }
      .onAppear { model.loadBarArrangement() }
      // Moving across lanes may remove the old view after the new one reported its frame.
      .onChange(of: Set(items.map(\.id))) { _, live in
        chips = chips.filter { live.contains($0.key) }
        if let drag, !live.contains(drag.id) { self.drag = nil }
      }
      .onDisappear { drag = nil; choosing = nil }

      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 3) {
          Text("左击七巧").font(WorkspaceType.row)
          if !model.divider.canChooseInline {
            Text("浮条模式下再点七巧收起，不按延时收起").font(.callout).foregroundStyle(Color.studioDetail)
          }
        }
        Spacer()
        if !model.clickForBar && model.statusClick != .menu {
          Text("当前 · " + model.statusClick.title).foregroundStyle(Color.studioDetail)
        }
        if model.divider.canChooseInline { modeButton(.inline) }
        modeButton(.strip)
        modeButton(.menu)
      }.padding(.horizontal, 16).padding(.vertical, 12).workspaceSurface()
        .featureTarget(model.divider.mode == .off && visit?.target == .collapse ? .collapse : .mode)

      if model.divider.mode != .off {
        WorkspaceGroup("菜单栏偏好", target: .collapse) {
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
      if popup {
        if divider.compact && divider.mode == .expanded && hasTargets {
          divider.collapseIfExpanded()
        }
      } else {
        model.barStrip.close()
        if divider.mode == .off {
          if supportsGroups && !divider.applicationMode { divider.applicationMode = true }
          divider.start()
          guard divider.mode != .off else { return }
        }
      }
      model.useBarPopover = popup
      model.clickForBar = true
      if !popup && !active && hasTargets { model.arrangeStatusItems() }
    } label: {
      Label(title, systemImage: active ? "checkmark.circle.fill" : symbol)
        .font(.body.weight(.medium)).padding(.horizontal, 14).frame(height: 32)
        .foregroundStyle(active ? Color.studioAccent : Color.studioInk)
        .background((active ? Color.foldOrange : Color.studioDetail).opacity(active ? 0.12 : 0.07), in: Capsule())
        .contentShape(Capsule())
    }.buttonStyle(.plain)
      .panelHint(menu ? "左击打开唤醒与设置菜单，保留图标分组" : popup ? "在菜单栏下方显示收起的图标，再点一次关闭浮条" : (supportsGroups ? "在菜单栏展开收起的图标，再点一次收起。⌥ 点七巧可找回全部图标" : "拖动换组后自动排列图标和分隔符"))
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
      .font(.system(size: 13, weight: .medium))
      .foregroundStyle(drag?.insertion?.section == section ? Color.studioAccent : Color.studioDetail)
      .frame(width: 94, alignment: .leading)
      .overlay(alignment: .trailing) { Divider().frame(height: 22).accessibilityHidden(true) }
      .accessibilityValue("\(rows.count) 个应用")
      if rows.isEmpty {
        if drag?.insertion?.section == section {
          insertionLine
          Text("松开放入").foregroundStyle(Color.studioAccent)
        } else {
          Text(c.loading ? "正在查找…" : "把应用拖到这里").foregroundStyle(Color.studioDetail)
        }
        Spacer()
      } else {
        ClayScroll(.horizontal, mapsVerticalWheel: true) {
          HStack(spacing: 7) {
            ForEach(rows) { row in
              let own = BarRules.isOwner(row.bundle)
              let fixed = row.bundle.lowercased().hasPrefix("com.apple.")
              let count = grouped[row.bundle.lowercased()]?.count ?? 1
              let choices = BarEntryChoices(model: model, row: row,
                filter: Binding(get: { c.barQuery }, set: { c.barQuery = $0 }), allowRemoval: true,
                didEdit: { edited = $0 })
              Group {
                HStack(spacing: 4) {
                  if own {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 20, height: 20)
                  } else if let symbol = row.systemSymbol {
                    ForEach((grouped[row.bundle.lowercased()] ?? []).prefix(4)) { entry in
                      Image(systemName: entry.systemSymbol ?? symbol).help(entry.name)
                    }
                  } else if let icon = c.groupIcons.icon(for: row) {
                    Image(nsImage: icon).resizable().scaledToFit().frame(width: 20, height: 20)
                      .accessibilityHidden(true)
                  } else if !row.appOnly || c.loading || (!c.trusted && row.pid != 0) {
                    Image(systemName: "app").frame(width: 20, height: 20).accessibilityHidden(true)
                  }
                  Text(row.name).lineLimit(1).frame(maxWidth: 112)
                    .foregroundStyle(row.pid == 0 && !own ? Color.studioDetail : Color.primary)
                  if count > 1 { Text("×\(count)").monospacedDigit() }
                }.padding(.horizontal, 7).frame(height: 34)
                  .contentShape(Rectangle())
              }
              .fixedSize()
              .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("bar-lanes")) } action: {
                chips[row.id] = $0
              }
              .opacity(drag?.id == row.id ? 0.45 : 1)
              .accessibilityElement(children: .combine)
              .accessibilityAddTraits(.isButton)
              .accessibilityAction { choosing = row.id }
              .focusable(!fixed && !c.loading)
              .onKeyPress(keys: [.return, .space]) { _ in
                guard !fixed, !c.loading else { return .ignored }
                choosing = row.id
                return .handled
              }
              .overlay {
                GeometryReader { proxy in
                  let origin = proxy.frame(in: .named("bar-lanes")).origin
                  BarChipInput(bundle: row.bundle, click: { choosing = row.id }, track: { point, ended in
                    let location = CGPoint(x: origin.x + point.x, y: origin.y + point.y)
                    if !ended {
                      // Lock the drag preview to the lane as well as rejecting an
                      // out-of-lane drop. Never turn a rejected drop into a reorder.
                      var preview = location
                      if own, let lane = lanes[.always] {
                        preview.y = lane.midY
                        preview.x = min(lane.maxX - 28, max(lane.minX + 116, location.x))
                      }
                      drag = Drag(id: row.id, location: preview, insertion: insertion(for: row, at: location))
                      return
                    }
                    defer { drag = nil }
                    guard drag?.id == row.id, revision == c.barLibrary.revision,
                      let slot = insertion(for: row, at: location) else { return }
                    let (target, peers, next) = (slot.section, slot.peers, slot.next)
                    if target == section {
                      let following = rows.drop(while: { $0.id != row.id }).dropFirst()
                        .first { !$0.bundle.lowercased().hasPrefix("com.apple.") }
                      if following?.id == next?.id { return }
                    }
                    choices.edit(target, revision: revision) {
                      try $0.placing(row, in: target, before: next?.bundle, visible: peers)
                    }
                  }, cancel: { if drag?.id == row.id { drag = nil } })
                }
              }
              .popover(isPresented: Binding(get: { choosing == row.id }, set: { if !$0 { choosing = nil } })) {
                VStack(alignment: .leading, spacing: 6) {
                  Text(row.name).font(.headline)
                  let movable = rows.filter { !$0.bundle.lowercased().hasPrefix("com.apple.") }
                  if movable.first?.id != row.id {
                    Button("移到最左侧") {
                      choosing = nil
                      choices.edit(section, revision: revision) {
                        try $0.placing(row, in: section, before: movable.first?.bundle, visible: movable)
                      }
                    }
                  }
                  if own { Text("七巧始终显示，可在本行拖动排序。") }
                  else { ForEach(BarSection.allCases, id: \.self) { target in
                    Button(target.rawValue) {
                      choosing = nil
                      choices.edit(target, revision: revision) {
                        try $0.moving(bundle: row.bundle, name: row.name, to: target)
                      }
                    }.disabled(target == section && c.rules.contains(row.bundle))
                  } }
                  if !own && row.appOnly && c.rules.contains(row.bundle) {
                    Divider()
                    Button("移除分组记录") {
                      choosing = nil
                      choices.edit(.always, revision: revision) { $0.removing(bundle: row.bundle) }
                    }
                  }
                }.padding(12)
              }
              .contextMenu { if !own && !fixed { choices } }
              .disabled(c.loading || fixed).allowsHitTesting(!c.loading && !fixed)
              .panelHint(own ? "七巧 · 始终显示，可在本行排序" : fixed ? "系统图标 · 由 macOS 管理" : row.name + (row.pid == 0 ? " · 打开应用后沿用此分组" : " · 同一应用的图标一起换组"))
            }
          }
        }.frame(height: 50)
      }
    }.padding(.horizontal, 12).frame(height: 58)
      .background(
        drag?.insertion?.section == section ? Color.foldOrange.opacity(0.11) : Color.studioDetail.opacity(0.065),
        in: RoundedRectangle(cornerRadius: 9)
      )
      .overlay {
        if drag?.insertion?.section == section {
          RoundedRectangle(cornerRadius: 9).strokeBorder(Color.studioAccent, lineWidth: 1.4)
            .allowsHitTesting(false)
        }
      }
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
      guard let view = panel.contentView else { return false }
      func drag(_ start: CGPoint, _ end: CGPoint) async -> Bool {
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
        return true
      }
      let owner = model.catalog.barAnchor.bundle
      guard let own = center(view, owner), var first = center(view, "calendar") else { return false }
      let initial = model.catalog.rules
      for forbidden in ["music", "quiet"] {
        guard let point = center(view, forbidden), await drag(own, point),
          model.catalog.rules == initial, center(view, owner) == own else { return false }
      }
      print("workspace owner locked=ordinary,private")
      first.x -= 12
      guard await drag(own, first), model.catalog.rules.always.first == owner else { return false }
      print("workspace bar-drag owner=first")
      guard let app = center(view, "demo"), var calendar = center(view, "calendar") else { return false }
      calendar.x -= 12
      guard await drag(app, calendar),
        model.catalog.rules.always == [owner, "demo", "calendar"],
        let left = center(view, owner), let middle = center(view, "demo"),
        let right = center(view, "calendar"), left.x < middle.x, middle.x < right.x
      else { return false }
      print("workspace bar-drag always=owner,demo,calendar")
      guard let drive = center(view, "drive"), var music = center(view, "music") else { return false }
      music.x -= 12
      guard await drag(drive, music), model.catalog.rules.position(of: "drive")?.index == 0,
        model.catalog.rules.position(of: "music")?.index == 1,
        let cloud = center(view, "drive"), let player = center(view, "music"), cloud.x < player.x
      else { return false }
      print("workspace bar-drag ordinary=drive,music,mail")
      guard let start = center(view, "calendar"),
        let end = center(view, "music"), model.catalog.rules.section("calendar") == .always
      else { return false }
      let ids = model.catalog.rows.map(\.id)
      guard await drag(start, end) else { return false }
      guard model.catalog.rules.section("calendar") == .ordinary,
        model.catalog.barLibrary.layouts.selected?.rules.section("calendar") == .ordinary,
        model.catalog.rows.map(\.id) == ids, ids.count == 6 else { return false }
      print("workspace bar-drag calendar=ordinary retained=6")
      // A cross-lane move must not lose the moved chip's geometry for the next drag.
      guard let mail = center(view, "mail"), let moved = center(view, "calendar"),
        await drag(mail, CGPoint(x: moved.x - 12, y: moved.y)),
        let a = center(view, "mail"), let b = center(view, "calendar"), a.x < b.x,
        let last = center(view, "music"), await drag(a, CGPoint(x: last.x + 18, y: last.y)),
        let restored = center(view, "mail"), let playerAfter = center(view, "music"),
        restored.x > playerAfter.x
      else { return false }
      print("workspace bar-drag consecutive=before-moved,append")
      return true
    }
  }
#endif
