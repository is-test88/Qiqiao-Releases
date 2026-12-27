import SwiftUI
import UniformTypeIdentifiers

extension Catalog {
  // Moving a scanned icon only changes group membership and order. A
  // rescan would discard the existing targets (and the next drag's anchors).
  func applyArrangement(_ next: BarRules) {
    applyRules(next)
    rules = next
    section = .always
  }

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
    let revision = barLibrary.revision
    choosingBarFile = true
    defer { choosingBarFile = false }
    guard panel.runModal() == .OK else { return false }
    guard model.tab == .bar, !model.settings, model.query.isEmpty, !model.divider.arranging,
      !barStorage.blocksList, barLibrary.revision == revision else {
      model.say("分组或页面已变化，请重新导入")
      return false
    }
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
      "仅清空七巧列表内的分组和排序，包括“始终隐藏”组。保留当前方案名称、其他方案和系统图标位置。备份包含应用名称和标识，保存并校验成功后才会清空。"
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
      model.say("已备份并清空当前分组")
      return true
    } catch BarLibrary.ClearError.stale {
      model.say(expired)
    } catch let error as POSIXError where error.code == .EEXIST {
      model.say("文件已存在，未覆盖、未清空。请换个文件名")
    } catch {
      model.say("备份失败，分组已保留。请换个位置保存")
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
    guard model.tab == .bar, !model.settings, model.query.isEmpty, barLibrary.layouts.selected == profile else {
      model.say("布局或页面已变化，请重新导出")
      return
    }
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
    Menu("工具条图标间距（" + strip.spacing.title + "）") {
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
  var didEdit: ((UUID) -> Void)?
  func edit(_ destination: BarSection, revision: UUID, _ transform: (BarRules) throws -> BarRules) {
    let c = model.catalog
    guard destination == .always || !BarRules.isOwner(row.bundle) else { return }
    c.refreshBarAccessIfNeeded()
    guard model.tab == .bar, !model.settings, model.query.isEmpty, c.isBar, !c.loading,
      c.collectionPlan == nil, !c.barStorage.blocksList, c.barLibrary.revision == revision,
      (c.rows.contains(where: { $0.id == row.id }) || row.id == c.barAnchor.id)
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
      guard c.barLibrary.commit(rules, replacing: c.rules, revision: revision) else {
        model.say("分组未变更，请重新选择")
        return
      }
      if model.configuring {
        c.applyArrangement(rules)
      } else {
        c.reloadLayout(section: destination)
      }
      didEdit?(c.barLibrary.revision)
      model.arrangeStatusItems()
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
      }.disabled(BarRules.isOwner(bundle) || (section == current && rules.contains(bundle)))
    }
    if allowRemoval && !BarRules.isOwner(bundle) && rules.contains(bundle) {
      Divider()
      Button("恢复默认显示") {
        edit(.always, revision: revision) { $0.removing(bundle: bundle) }
      }
    }
  }
}

extension Model {
  /// A button left on screen must never undo a newer edit from another menu.
  func undoBarEdit(_ revision: UUID) {
    guard configuring, tab == .bar, query.isEmpty, catalog.isBar, !catalog.loading,
      !catalog.barStorage.blocksList, !catalog.choosingBarFile, !divider.arranging,
      catalog.collectionPlan == nil, catalog.barLibrary.canUndo, catalog.barLibrary.revision == revision,
      catalog.barLibrary.layouts.selected?.rules == catalog.rules else {
      say("分组已变化或正在处理，请重新选择")
      return
    }
    catalog.barLibrary.undo()
    catalog.applyArrangement(catalog.barLibrary.layouts.selected?.rules ?? BarRules())
    arrangeStatusItems()
  }
}

struct BarLayoutMenu: View {
  let model: Model
  private var catalog: Catalog { model.catalog }
  @State private var removal: BarProfiles.Profile?
  @State private var removalRevision: UUID?

  private func current(_ revision: UUID) -> Bool {
    guard model.configuring, model.tab == .bar, model.query.isEmpty,
      !catalog.barStorage.blocksList, !catalog.choosingBarFile,
      !model.divider.arranging, catalog.barLibrary.revision == revision else {
      model.say("分组已变化或正在处理，请重新选择")
      return false
    }
    return true
  }

  private func apply(forceArrange: Bool = false) {
    catalog.reloadLayout()
    if forceArrange || model.divider.mode != .off { model.arrangeStatusItems() }
  }

  var body: some View {
    let library = catalog.barLibrary
    let layouts = library.layouts
    let revision = library.revision
    return Menu("布局") {
      Button("撤销上次分组更改") {
        guard current(revision) else { return }
        catalog.barLibrary.undo()
        apply(forceArrange: true)
      }.disabled(!library.canUndo)
      if !layouts.profiles.isEmpty {
        Menu("切换布局") {
          ForEach(layouts.profiles) { profile in
            Button((profile.id == layouts.selected?.id ? "✓ " : "") + profile.name) {
              guard current(revision) else { return }
              catalog.barLibrary.change { _ = $0.select(profile.id) }
              apply(forceArrange: true)
            }
          }
        }
      }
      Button("将当前分组存为新布局") {
        guard current(revision) else { return }
        let rules = layouts.selected?.rules ?? catalog.rules
        catalog.barLibrary.change { _ = $0.add(name: "我的分组", rules: rules) }
        apply()
      }.disabled(layouts.profiles.count >= BarLibrary.maxLayouts)
      Button("导入布局…") {
        guard current(revision) else { return }
        if catalog.importLayouts(model), model.divider.mode != .off { model.arrangeStatusItems() }
      }.disabled(layouts.profiles.count >= BarLibrary.maxLayouts)
      if let selected = layouts.selected {
        Button("导出当前布局…") {
          if current(revision) { catalog.exportLayout(selected, model: model) }
        }
        Divider()
        if let request = library.pendingClear {
          Button("备份并清空分组…") {
            guard current(revision) else { return }
            if catalog.clearLayout(request, model: model) { model.divider.refreshVisibility() }
          }
        }
        Button("删除当前布局…", role: .destructive) {
          guard current(revision) else { return }
          removalRevision = revision
          removal = selected
        }
      }
    }.clayMenu().fixedSize()
      .disabled(model.divider.arranging || catalog.choosingBarFile)
      .alert("删除当前布局？", isPresented: Binding(
        get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal
      ) { selected in
        Button("删除布局", role: .destructive) {
          guard let revision = removalRevision, current(revision),
            catalog.barLibrary.layouts.selected == selected else { return }
          catalog.barLibrary.change { profiles in
            profiles.remove(selected.id)
            if let first = profiles.profiles.first { _ = profiles.select(first.id) }
          }
          apply()
        }
        Button("取消", role: .cancel) {}
      } message: { selected in
        Text("将移除「" + selected.name + "」并使用剩余的首个布局。没有其他布局时恢复空分组。可从布局菜单撤销。")
      }
  }
}
