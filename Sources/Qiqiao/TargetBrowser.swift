import SwiftUI

struct AccessibilitySettingsButton: View {
  var body: some View {
    Button("打开辅助功能设置") {
      PermissionPane.accessibility.open()
    }
  }
}

struct TargetBrowser: View {
  let model: Model
  @Binding var filter: String
  private var c: Catalog { model.catalog }
  private var bar: Bool { model.tab == .bar }

  var body: some View {
    let rows = c.filtered(filter)
    VStack(spacing: 13) {
      toolbar
      status(rows)
      if rows.isEmpty {
        Spacer()
        let placeholder = filter.isEmpty || c.loading ? c.loadingPlaceholder : "没有匹配项"
        if bar, let group = c.publicAlternative(for: filter) {
          Label("当前分组没有匹配项", systemImage: "magnifyingglass").font(.headline)
          HStack {
            Button("查看「" + group.rawValue + "」中的匹配项") {
              c.followBarMatch(group, query: filter)
            }.buttonStyle(ClayButton(primary: true)).accessibilityHint("切换分组，保留搜索内容")
              #if PREVIEW_FIXTURES
                .background(ManagementTarget(kind: .barMatch).allowsHitTesting(false))
              #endif
            Button("清除搜索") { filter = "" }.buttonStyle(ClayButton(inline: true))
          }
        } else {
          Label(
            placeholder,
            systemImage: filter.isEmpty
              ? (bar ? "menubar.rectangle" : "macwindow") : "magnifyingglass"
          )
          .font(.headline)
          HStack {
            if !filter.isEmpty {
              Button("清除搜索") { filter = "" }
            }
            if !bar && !c.loading && c.filters.restrictionCount > 0 {
              Button("清除筛选") { c.clearWindowFilters() }
                .panelHint("保留搜索词和排列方式，查找全部窗口与应用")
            } else if bar && filter.isEmpty && !c.loading && c.access != .needsPermission
              && !c.barStorage.blocksList {
              Button("管理图标分组") { model.configure(.bar) }
                .panelHint("查看和调整分组，或从布局菜单导入方案")
            }
          }
        }
        Spacer()
      } else {
        ClayScroll {
          LazyVStack(spacing: 7) {
            ForEach(rows) { row in line(row) }
          }
        }
      }
      if !bar {
        HStack(spacing: 12) {
          windowSettings
          Spacer()
        }
      }
    }.padding(4)
    #if PREVIEW_FIXTURES
      .task {
        if bar && CommandLine.arguments.contains("--snapshot")
          && CommandLine.arguments.contains("--bar-search-check") { filter = "sjgj" }
      }
      .onChange(of: c.section) { _, group in
        if CommandLine.arguments.contains("--snapshot"), CommandLine.arguments.contains("--bar-search-check"),
          group == .always, filter == "sjgj", c.filtered(filter).map(\.bundle) == ["design"] {
          print("workspace bar=public-match query=retained results=1")
        }
      }
    #endif
  }

  @ViewBuilder private var toolbar: some View {
    HStack(spacing: 12) {
      search
      progress
      if !bar { WindowFilterMenu(catalog: c) }
      refresh
    }
    if bar {
      HStack {
        sections
        Spacer()
        if !c.barRecents.isEmpty && c.section != .privateItems {
          BarRecentMenu(model: model, filter: $filter)
        }
      }
    }
  }

  private var search: some View {
    ClaySearch(
      hint: bar ? "查找菜单栏图标" : (c.trusted ? "查找窗口或应用" : "查找应用"),
      query: $filter, focusRequest: bar ? c.barSearchFocus : nil
    )
    #if PREVIEW_FIXTURES
      .onGeometryChange(for: Int.self) {
        Int($0.size.width)
      } action: { width in
        if CommandLine.arguments.contains("--snapshot") {
          print("target-search width=\(width)")
        }
      }
    #endif
  }

  @ViewBuilder private var progress: some View {
    if c.loading { ProgressView().controlSize(.small).accessibilityLabel("正在查找") }
  }

  @ViewBuilder private var sections: some View {
    if bar {
      ClaySegments(
        values: BarSection.allCases,
        selection: Binding(
          get: { c.section },
          set: {
            if c.section != $0 { filter = "" }
            c.section = $0
          })
      ) { section in
        section.rawValue + " "
          + String(c.listedBarRows.filter { c.rules.section($0.bundle) == section }.count)
      }.frame(width: 273).help("按住 ⇧ 点击七巧或分隔符，切换非空公开分组")
        #if PREVIEW_FIXTURES
          .background(ManagementTarget(kind: .barSections).allowsHitTesting(false))
        #endif
    }
  }

  @ViewBuilder private var windowSettings: some View {
    Button("切换设置") { model.cycleProfile.open() }
      .panelHint("主题、显示延时和动效，导入或导出切换设置")
    Button("切换例外") {
      model.cycleRules.open()
    }.panelHint("从所有切换组合排除应用或窗口，或为前台应用让出快捷键")
  }

  @ViewBuilder private var refresh: some View {
    if bar && c.groupUnavailable {
      Button("重新连接") {
        if !model.divider.showingAllTemporarily { model.divider.hold() }
        c.refresh(bar: true)
      }.panelHint("重新查找图标，保留最左区的收起状态和临时计时")
    } else {
      Button("刷新") { c.refresh(bar: bar) }
    }
  }

  @ViewBuilder var divider: some View {
    let d = model.divider
    if d.compact {
      if AppEnvironment.sandboxed || ProcessInfo.processInfo.operatingSystemVersion.majorVersion != 27 {
        Button("聚合工具条") { model.toggleBarStrip() }
          .panelHint("当前版本未接管系统图标，只显示公开分组")
      } else {
        if d.mode != .off {
          Button(d.mode == .collapsed ? "展开" : "收起") { d.toggle() }
        }
        Menu {
          Text("按当前方案收起应用，不移动系统图标")
          Text("本地兼容模式使用非公开接口，部分系统项目可能暂时隐藏")
          Text("⌥ 点击七巧或退出七巧可恢复全部图标")
          if d.mode == .off {
            Button("启用按应用收展") {
              d.applicationMode = true
              d.start()
              if d.mode != .off { model.useDefaultBarClick() }
            }
          } else {
            Button("显示全部并保持") { d.hold() }
            Menu("自动收起") {
              ForEach(DividerPreferences.delays, id: \.self) { n in
                Button((d.seconds == n ? "✓ " : "") + (n == 0 ? "不自动收起" : "展开 \(n) 秒后收起")) {
                  d.seconds = n
                }
              }
            }
            Button("停用并恢复全部图标") { d.stop() }
          }
        } label: {
          if d.mode == .off { Text("按应用收展") } else { Image(systemName: "ellipsis") }
        }.clayMenu().fixedSize().accessibilityLabel("按应用收展设置").panelHint("按应用收展设置")
      }
    } else if d.mode == .off {
      Button("添加分隔符") { d.start() }.panelHint("添加后按住 ⌘ 拖动图标，分隔符左侧可收起")
    } else {
      Button(d.showingAllTemporarily ? "恢复" : d.mode == .collapsed ? "展开" : "收起") { d.toggle() }
      Menu {
        if d.canCollapseBoth {
          Button("收起锁和箭头左侧的两区") { d.collapseBoth() }
        }
        Button("始终隐藏区…") {
          if d.privateMode == .expanded && !d.showingAllTemporarily { d.expand(automatic: false) }
          d.editingPrivate = true
        }
        if d.privateMode == .collapsed {
          Button("临时显示全部") { d.showAllTemporarily() }
          Button("显示全部并保持") { d.showPrivateItems() }
        }
        if d.showingAllTemporarily {
          Button("立即恢复原布局") { d.restoreTemporary() }
          Button("显示全部并保持") { d.showPrivateItems() }
        } else {
          Button("保持展开") { d.hold() }
        }
        Text(d.optionHint + " · 右键可恢复")
        Divider()
        Menu("空白单击 · \(d.blank.title)") {
          Text("仅在收起后单击分隔符自身左侧空白时生效")
          Text("箭头、⌥ 点击、⇧ 点击和右键操作不变")
          Picker("空白单击", selection: Binding(get: { d.blank }, set: { d.blank = $0 })) {
            ForEach(DividerBlankAction.allCases, id: \.self) { action in
              Text(action.title).tag(action)
            }
          }.pickerStyle(.inline)
          Text("选择「展开」时沿用自动收起设置")
          Text("选择「保持展开」时需手动收起")
        }
        .accessibilityHint("仅在收起后单击分隔符自身左侧空白时生效，箭头、Option 点击、Shift 点击和右键操作不变")
        Menu("停留展开 · \(d.hover.title)") {
          Text("收起后，停在分隔符自身左侧的空白处")
          Text("菜单栏其他位置不会触发展开")
          Picker("停留时长", selection: Binding(get: { d.hover }, set: { d.hover = $0 })) {
            ForEach(DividerHover.allCases, id: \.self) { delay in
              Text(delay.title).tag(delay)
            }
          }.pickerStyle(.inline)
        }
        Menu(d.seconds == 0 ? "自动收起 · 关闭" : "自动收起 · \(d.seconds) 秒") {
          ForEach(DividerPreferences.delays, id: \.self) { n in
            Button((d.seconds == n ? "✓ " : "") + (n == 0 ? "不自动收起" : "展开 \(n) 秒后收起")) {
              d.seconds = n
            }
          }
        }
        Button("还原触发设置") { d.resetTriggers() }
          .accessibilityHint("还原空白单击、停留展开和自动收起三项设置")
        Text("本机自动记住这三项设置")
        Toggle("启动七巧时收起左侧图标",
          isOn: Binding(get: { d.collapseAtLaunch }, set: { d.collapseAtLaunch = $0 }))
        Text("移除分隔符会关闭启动收起")
        Divider()
        Button(d.tiled ? "退出原生平铺" : "原生平铺 · 保持展开") { d.toggleTiles() }
          .disabled(d.showingAllTemporarily)
        Menu("分隔符动效 · " + d.speed.rawValue) {
          ForEach(BarDivider.Speed.allCases, id: \.self) { speed in
            Button(speed.rawValue) { d.speed = speed }
          }
          Text("仅本次运行，不修改系统动效")
        }
        Button("恢复并移除分隔符") { d.stop() }
      } label: {
        Image(systemName: "ellipsis")
      }.clayMenu().fixedSize()
        .accessibilityLabel("分隔符设置与恢复")
        .accessibilityHint("可设置空白单击、停留展开和自动收起，或恢复并移除分隔符")
        .panelHint("分隔符设置与恢复")
    }
  }

  private var removeDivider: some View {
    Button(model.divider.compact ? "停用收展" : "移除分隔符") { model.divider.stop() }.panelHint("停止管理并恢复图标")
  }

  private func statusText(_ rows: [Target]) -> String {
    if !bar {
      if c.trusted {
        return c.filters.windowScope == .all
          ? "选择要切换的窗口" : "筛选只影响此列表，不影响 ⌥ Tab"
      }
      return c.access == .sandbox
        ? "按应用切换 · 按屏幕筛选仅含可见窗口" : "授权前可以直接切换应用"
    }
    if c.access == .needsPermission { return "当前仅显示已配置的运行中应用 · 允许辅助功能后识别图标" }
    if c.access == .sandbox { return "只能打开已分组的运行中应用，无法直接点按图标" }
    if c.retrying { return "正在重新查找菜单栏图标…" }
    if c.groupUnavailable { return "暂时找不到图标，可在图标分组中查看应用" }
    if model.divider.mode != .off {
      if model.divider.compact { return "按当前分组收展 · ⌥ 点击七巧恢复全部图标" }
      return "⌘ 拖动调整系统顺序 · " + model.divider.optionHint + " · 右键分隔符恢复"
    }
    return "只显示已识别的菜单栏图标 · 新图标默认始终显示"
  }

  private func status(_ rows: [Target]) -> some View {
    HStack {
      if !bar && c.filters.desktopScope != .all {
        Text(c.filters.desktopScope.hint).font(.callout).lineLimit(2)
          .panelHint("只筛选此列表，不影响 ⌥ Tab")
        Button("全部桌面") {
          c.filters.desktopScope = .all
          c.refresh(bar: false)
        }.panelHint("不按窗口位置筛选，保留其他条件")
      } else if bar, let recovery = model.divider.recovery {
        Image(systemName: "info.circle").accessibilityHidden(true)
        Text(recovery).font(.callout).lineLimit(
          nil
        ).help(recovery)
        if model.barStrip.allowed && !model.barStrip.visible {
          Button("显示聚合工具条") { model.toggleBarStrip() }
            .panelHint("另开工具条访问公开分组，不移动系统图标")
            .accessibilityHint("另开工具条访问公开分组，不移动系统图标")
            #if PREVIEW_FIXTURES
              .background(ManagementTarget(kind: .barRecovery).allowsHitTesting(false))
            #endif
          removeDivider.buttonStyle(ClayButton(inline: true))
        } else {
          removeDivider
        }
      } else {
        Text(statusText(rows)).font(.callout)
      }
      Spacer()
      if !bar && c.filters.windowScope != .all {
        Button("全部状态") { c.filters.windowScope = .all }.panelHint("保留其他筛选条件")
      }

      if c.access == .needsPermission { AccessibilitySettingsButton() }
    }
  }

  private func line(_ row: Target) -> some View {
    let canMove =
      bar && row.systemSymbol == nil && filter.isEmpty && !c.loading && !c.barStorage.blocksList
      && (c.rules.position(of: row.bundle)?.count ?? 0) > 1
    let contents = HStack {
      if canMove {
        Image(systemName: "line.3.horizontal").foregroundStyle(Color.clayCaption)
          .frame(width: 22, height: 24).contentShape(Rectangle())
          .draggable(BarRowMove(row: row.id, revision: c.barLibrary.revision))
          .panelHint("拖到同组应用所在位置，仅调整七巧列表。同一应用的图标会一起移动")
          .accessibilityHidden(true)
      }
      if row.pid > 0 {
        let size: CGFloat = 30
        Group {
          if let symbol = row.systemSymbol {
            Image(systemName: symbol).resizable().scaledToFit().padding(3)
          } else if let icon = NSRunningApplication(processIdentifier: row.pid)?.icon {
            Image(nsImage: icon).resizable().scaledToFit()
          } else {
            Image(systemName: bar ? "menubar.rectangle" : "macwindow").resizable().scaledToFit()
              .foregroundStyle(Color.clayCaption)
          }
        }.frame(width: size, height: size).accessibilityHidden(true)
      }
      workspaceTitle(row)
      Spacer(minLength: 0)
      rowActions(row).fixedSize()
    }
    return
      contents
      .padding(.vertical, 5)
      .clayRow().modifier(BarRowDrop(model: model, row: row, enabled: canMove))
  }

  private func workspaceTitle(_ row: Target) -> some View {
    let window = !bar && !row.appOnly && !row.detail.isEmpty
    let title = window ? row.detail : row.name
    var parts = [window ? row.name : row.detail]
    if !bar {
      if row.hidden { parts.append("已隐藏") }
      if row.fullScreen == true { parts.append("全屏") }
      if row.minimized { parts.append("已最小化") }
    }
    let detail = parts.filter { !$0.isEmpty }.joined(separator: " · ")
    return VStack(alignment: .leading, spacing: 3) {
      Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
      if !detail.isEmpty {
        Text(detail).font(.callout).foregroundStyle(Color.clayCaption)
          .lineLimit(1).truncationMode(.middle)
      }
    }.accessibilityElement(children: .combine)
      .help([title, detail].filter { !$0.isEmpty }.joined(separator: " · "))
  }

  @ViewBuilder private func rowActions(_ row: Target) -> some View {

    if row.pid > 0 {
      if !bar && !row.appOnly && c.trusted {
        Button("查标签页") {
          guard !c.isBar, c.trusted, c.rows.contains(where: { $0.id == row.id }) else { return }
          c.tabs.show(row, desktop: c.desktop)
        }.disabled(c.actionTarget != nil).panelHint("查找此窗口公开的标签页")
      }
      if !bar && row.canPreview {
        Button {
          c.previewWindow(row)
        } label: {
          Label("预览", systemImage: "eye").font(.callout)
            .padding(.horizontal, 6).frame(height: 30).contentShape(Rectangle())
        }.buttonStyle(SoftPress(raised: false))
          .accessibilityLabel("预览" + row.name + "，" + row.detail)
          .panelHint("预览窗口，需要录屏权限")
      }
      if !bar && row.appOnly { openApp(row) }
      if !row.appOnly {

        let title = bar ? "点按图标" : (row.minimized ? "恢复窗口" : "切换窗口")
        Button(title) { c.open(row, bar: bar, model: model, query: bar ? filter : "") }
          .accessibilityLabel(title + "，" + row.name + "，" + row.detail).panelHint(title + " · " + row.name)
      }
      if !bar {
        if c.actionTarget == row.id {
          ProgressView().controlSize(.small).accessibilityLabel("正在处理…")
        } else {
          WindowMenu(model: model, row: row).disabled(c.actionTarget != nil)
        }
      }

    }
    if bar && row.systemSymbol == nil && !row.bundle.isEmpty {
      BarEntryMenu(model: model, row: row, filter: $filter)
    }
  }

  @ViewBuilder private func openApp(_ row: Target) -> some View {
    let open = { c.open(row, bar: bar, model: model, application: true, query: bar ? filter : "") }
    Button("打开应用", action: open).accessibilityLabel("打开应用，\(row.name)")
  }
}

private struct BarRecentMenu: View {
  let model: Model
  @Binding var filter: String
  var body: some View {
    let c = model.catalog
    let history = c.barRecents
    let revision = c.recentRevision
    let recent = history.recent(in: c.listedBarRows.filter { c.rules.section($0.bundle) != .privateItems })
    return Menu {
      if !history.lastQuery.isEmpty {
        Button("恢复查找「" + String(history.lastQuery.prefix(24)) + "」") {
          guard model.tab == .bar, !model.settings, model.query.isEmpty,
            let term = c.restoreBarQuery(history, revision: revision) else { return }
          filter = term
        }
        Divider()
      }
      Text(recent.isEmpty ? "最近的应用均不在列表中" : "打开最近使用的应用")
      ForEach(recent) { row in
        Button(row.name) { c.open(row, bar: true, model: model, application: true) }
      }
      Divider()
      Button("清除最近使用和查找", role: .destructive) {
        guard model.tab == .bar, !model.settings, model.query.isEmpty,
          revision == c.recentRevision, history == c.barRecents else { return }
        c.clearBarRecents()
        filter = ""
      }
    } label: {
      Label("最近", systemImage: "clock.arrow.circlepath")
    }.clayMenu().fixedSize().panelHint("仅本次运行，始终隐藏组不记录")
  }
}
