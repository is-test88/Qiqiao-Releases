import SwiftUI
import UniformTypeIdentifiers

extension Catalog {
  func reloadLayout(section destination: BarSection? = nil) {
    let next = barLibrary.layouts.selected?.rules ?? BarRules()
    applyRules(next)
    refresh(bar: true)
    if let destination, next.hasRules { section = destination }
  }

  func importLayouts(_ model: Model) -> Bool {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.propertyList]
    panel.allowsMultipleSelection = true
    panel.message = "一次最多 8 个七巧或兼容的分组文件。只读取应用分组。导入的方案遵循当前分组保存设置。"
    choosingBarFile = true
    defer { choosingBarFile = false }
    guard panel.runModal() == .OK, model.tab == .bar else { return false }
    do {
      try barLibrary.load(panel.urls)
      reloadLayout()
      model.say("已添加 \(panel.urls.count) 个方案")
      return true
    } catch {
      model.say("未导入。请检查文件格式、大小和数量，原方案已保留")
      return false
    }
  }

  func clearLayout(_ request: BarLibrary.ClearRequest, model: Model) -> Bool {
    guard !choosingBarFile else { return false }
    func stillCurrent() -> Bool {
      model.tab == .bar && !model.settings && model.query.isEmpty
        && barLibrary.pendingClear == request
    }
    let expired = "方案或页面已变化，未清空。请重新选择"
    let cancelled = "已取消，分组保持不变"
    guard stillCurrent() else {
      model.say(expired)
      return false
    }
    choosingBarFile = true
    defer { choosingBarFile = false }

    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "备份并清空「\(request.profile.name)」的全部分组？"
    alert.informativeText =
      "仅清空七巧列表内的分组和排序，包括“始终隐藏”组。保留当前方案名称、其他方案和系统图标位置。备份包含应用名称和标识，保存并校验成功后才会清空。可在「分组」中撤销。"
    alert.addButton(withTitle: "取消").keyEquivalent = "\r"
    alert.addButton(withTitle: "备份并清空…").hasDestructiveAction = true
    guard alert.runModal() == .alertSecondButtonReturn else {
      model.say(cancelled)
      return false
    }
    guard stillCurrent() else {
      model.say(expired)
      return false
    }

    let panel = NSSavePanel()
    panel.allowedContentTypes = [.propertyList]
    panel.nameFieldStringValue = "七巧分组备份-" + String(UUID().uuidString.prefix(8)) + ".plist"
    panel.prompt = "保存并清空"
    panel.message = "请选择新文件名。不会覆盖已有文件，取消将保留全部分组。"
    guard panel.runModal() == .OK, let url = panel.url else {
      model.say(cancelled)
      return false
    }
    guard stillCurrent() else {
      model.say(expired)
      return false
    }
    do {
      try barLibrary.clear(request, backup: url)
      reloadLayout()
      model.say("已校验备份并清空当前列表分组，可在「分组」中撤销")
      return true
    } catch BarLibrary.ClearError.stale {
      model.say(expired)
    } catch let error as POSIXError where error.code == .EEXIST {
      model.say("文件已存在，未覆盖、未清空。请换个文件名")
    } catch {
      model.say("备份写入或校验失败，未清空。请换用新的可写文件")
    }
    return false
  }

  func exportLayout(_ profile: BarProfiles.Profile, model: Model) {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.propertyList]
    panel.nameFieldStringValue = "七巧分组.plist"
    panel.message = "请使用新文件名。文件包含应用名称和标识，包括始终隐藏组。"
    choosingBarFile = true
    defer { choosingBarFile = false }
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      try BarLibrary.save(profile.rules, to: url)
      model.say("已导出「\(profile.name)」")
    } catch {
      model.say("未导出。请选择可写位置和未使用的文件名")
    }
  }
}

struct BarSpacingMenu: View {
  let strip: BarStrip

  var body: some View {
    Menu("工具条图标间距 · " + strip.spacing.title) {
      Picker("图标间距", selection: Binding(get: { strip.spacing }, set: { strip.setSpacing($0) })) {
        ForEach(BarStripSpacing.allCases, id: \.self) { value in
          Text(value.title).tag(value)
        }
      }.pickerStyle(.inline).labelsHidden()
      Divider()
      Text("只调整七巧工具条，系统菜单栏间距由 macOS 管理")
    }
  }
}

struct BarLibraryMenu: View {
  let model: Model
  @Binding var filter: String
  @State private var removing: BarProfiles.Profile?
  var body: some View {
    let c = model.catalog
    let layouts = c.barLibrary.layouts
    Menu {
      if model.configuring {
        if model.divider.compact && model.divider.applicationMode && model.divider.mode != .off {
          Button("停止收起并显示全部图标") { model.divider.stop() }
        }
        Button("重新查找菜单栏图标") { model.loadBarArrangement(force: true) }.disabled(c.loading)
        Divider()
      }
      Button(model.barStrip.visible ? "关闭聚合工具条" : "显示聚合工具条") { model.toggleBarStrip() }
      BarSpacingMenu(strip: model.barStrip)
      Divider()
      Button("收起尚未设置规则的新图标…") {
        guard c.barLibrary.canEditSelection else {
          model.say("分组方案已满，请先选择一个已有方案")
          return
        }
        guard let plan = BarCollectPlan(c) else {
          model.say("没有可移动的运行中应用，或分组正在更新")
          return
        }
        c.collectionPlan = plan
      }.disabled(c.loading || c.barStorage.busy || c.barStorage.blocksList || !c.listedBarRows.contains {
        !$0.appOnly && !c.rules.contains($0.bundle)
      })
      let unavailable = c.unavailableBarRules
      Menu("本组未检测到的图标（\(unavailable.count)）") {
        ForEach(unavailable) { app in
          Menu(app.name + " · " + app.bundle) {
            BarEntryChoices(model: model, row: app, filter: $filter, allowRemoval: true)
          }
        }
      }.disabled(unavailable.isEmpty)
      Button("导入分组…") { if c.importLayouts(model) { filter = "" } }
        .disabled(layouts.profiles.count >= 32)
      if let selected = layouts.selected {
        Button("导出当前分组…") { c.exportLayout(selected, model: model) }
          .disabled(!selected.rules.hasRules)
        Button("复制当前方案") {
          c.barLibrary.change { _ = $0.add(name: selected.name, rules: selected.rules) }
          c.reloadLayout(section: c.section)
        }.disabled(layouts.profiles.count >= 32)
        if let request = c.barLibrary.pendingClear {
          Button("备份并清空当前分组…", role: .destructive) {
            if c.clearLayout(request, model: model) { filter = "" }
          }
        }
        Button("移除当前方案…", role: .destructive) { removing = selected }
      }
      if !model.configuring {
        Button("撤销上次修改") {
          c.barLibrary.undo()
          c.reloadLayout()
          filter = ""
        }.disabled(!c.barLibrary.canUndo)
      }
      Divider()
      ForEach(layouts.profiles) { profile in
        Button((profile.id == layouts.selected?.id ? "✓ " : "") + profile.name) {
          guard profile.id != layouts.selected?.id else { return }
          c.barLibrary.change { _ = $0.select(profile.id) }
          c.reloadLayout()
          filter = ""
        }
      }
    } label: {
      Label("管理分组", systemImage: "folder")
    }.clayMenu().fixedSize().panelHint("分组可用于按应用收展，排序仅影响列表")
      .confirmationDialog(
        "移除当前方案？",
        isPresented: Binding(
          get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing
      ) { profile in
        Button("移除「\(profile.name)」", role: .destructive) {
          c.barLibrary.change { $0.remove(profile.id) }
          c.reloadLayout()
          filter = ""
        }
      } message: { _ in
        Text("导出的文件保持不变。")
      }
  }
}

struct BarEntryMenu: View {
  let model: Model
  let row: Target
  @Binding var filter: String
  var body: some View {
    Menu {
      BarEntryChoices(model: model, row: row, filter: $filter)
    } label: {
      Text(model.catalog.rules.section(row.bundle).rawValue)
    }.clayMenu().fixedSize().accessibilityLabel("调整\(row.name)的分组")
      .panelHint("同一应用的图标一起换组")
      .accessibilityAdjustableAction { direction in
        let c = model.catalog
        guard let position = c.rules.position(of: row.bundle) else { return }
        let step: Int
        switch direction {
        case .increment: step = 1
        case .decrement: step = -1
        @unknown default: return
        }
        guard (0..<position.count).contains(position.index + step) else { return }
        BarEntryChoices(model: model, row: row, filter: $filter)
          .edit(c.rules.section(row.bundle), revision: c.barLibrary.revision) {
            try $0.reordered(bundle: row.bundle, by: step)
          }
      }
  }
}

struct BarEntryChoices: View {
  let model: Model
  let row: Target
  @Binding var filter: String
  var allowRemoval = false
  func edit(_ destination: BarSection, revision: UUID, _ transform: (BarRules) throws -> BarRules) {
    let c = model.catalog
    c.refreshBarAccessIfNeeded()
    guard model.tab == .bar, !model.settings, model.query.isEmpty, c.isBar, !c.loading,
      c.collectionPlan == nil, !c.barStorage.blocksList, c.barLibrary.revision == revision,
      c.rows.contains(where: { $0.id == row.id })
    else {
      model.say("列表已更新，请重新选择")
      return
    }
    do {
      let rules = try transform(c.rules)
      guard c.barLibrary.canEditSelection else {
        model.say("分组方案已满，请先选择一个已有方案")
        return
      }
      let newGroup = destination != .always && c.rules.section(row.bundle) != destination
      let eligible = BarVisibilityPlan(running: [], hidden: [row.bundle], owner: Bundle.main.bundleIdentifier ?? "") != nil
      let wasCollapsed = model.divider.mode == .collapsed
      guard c.barLibrary.commit(rules, replacing: c.rules, revision: revision) else {
        model.say("分组未变更，请重新选择")
        return
      }
      // The revision observer already refreshed a collapsed bar. Do not retry
      // a failed safety check, or treat reordering a row as a collapse request.
      if newGroup && eligible && !wasCollapsed { model.applyBarGroups() }
      if model.configuring {
        // Grouping changes membership, not the identity of the scanned AX items.
        // Keep the live rows and glyphs stable for the next drag.
        c.applyRules(rules)
        c.rules = rules
        c.section = .always
      } else {
        c.reloadLayout(section: destination)
      }
      filter = ""
    } catch { model.say("分组过大或名称无效，已保留原方案") }
  }
  var body: some View {
    let rules = model.catalog.rules
    let revision = model.catalog.barLibrary.revision
    let bundle = row.bundle
    let current = rules.section(bundle)
    ForEach(BarSection.allCases, id: \.self) { section in
      Button {
        edit(section, revision: revision) { try $0.moving(bundle: bundle, name: row.name, to: section) }
      } label: {
        if section == current { Label(section.rawValue, systemImage: "checkmark") }
        else { Text(section.rawValue) }
      }.disabled(section == current && rules.contains(bundle))
    }
    if allowRemoval && rules.contains(bundle) {
      Divider()
      Button("恢复默认显示") {
        edit(.always, revision: revision) { $0.removing(bundle: bundle) }
      }
    }
  }
}
