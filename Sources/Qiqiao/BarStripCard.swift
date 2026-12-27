import SwiftUI

struct BarStripCard: View {
  @Bindable var strip: BarStrip
  @FocusState private var focused: Bool
  @State private var hovered: UUID?
  @FocusState private var focusedTile: UUID?
  @State private var glyphs: [UUID: CGImage] = [:]
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.clayQuiet) private var quiet

  var body: some View { panelContent.panelHintLayer() }

  @ViewBuilder private var panelContent: some View {
    let page = strip.page
    let rows = page.section == .privateItems ? [] : page.items
    Group {
      if strip.collapsedOnly {
        ribbon(page, rows)
      } else {
        VStack(spacing: 6) {
          header(page).frame(height: 28)
          icons(rows).frame(height: 50)
          footer(page, rows).frame(height: 22)
        }
        .padding(.horizontal, 14)
        .frame(width: strip.width, height: 124)
        .studioGlass(21)
      }
    }
    .task(id: rows.map(\.id)) {
      glyphs = strip.previewGlyphs(for: rows)
      let result = await strip.glyphs(for: rows)
      if !Task.isCancelled { glyphs = strip.previewGlyphs(for: rows).merging(result) { _, live in live } }
    }
    .buttonStyle(StripButton())
    .foregroundStyle(Color.primary)
    .font(.system(size: 12, weight: .semibold, design: .rounded))
    .environment(\.clayQuiet, quiet || reduce)
  }

  private func ribbon(_ page: BarStripPage, _ rows: [Target]) -> some View {
    let caption = !strip.message.isEmpty || rows.contains { $0.id == (hovered ?? focusedTile) } ||
      (strip.searchFocus != nil && !rows.isEmpty)
    return VStack(spacing: 0) {
      if strip.searchFocus != nil {
        TextField("搜索收起的图标", text: $strip.query)
          .textFieldStyle(.roundedBorder).focused($focused)
          .onChange(of: strip.searchFocus, initial: true) { _, _ in focused = true }
          .onSubmit {
            if let item = strip.highlighted { strip.open(item, application: item.appOnly) }
          }.frame(height: 32)
      }
      HStack(spacing: 2) {
        if page.pages > 1 {
          Button { strip.turn(-1) } label: {
            Image(systemName: "chevron.left").frame(width: 18, height: 30)
          }.keyboardShortcut(.leftArrow, modifiers: .command).disabled(page.page == 0)
            .accessibilityLabel("上一页").panelHint("上一页（第 \(page.page + 1) 页，共 \(page.pages) 页）")
        }
        if rows.isEmpty {
          if strip.loading {
            ProgressView().controlSize(.small)
          } else if strip.query.isEmpty {
            Button("选择要收起的图标…", action: strip.manage).foregroundStyle(Color.studioAccent)
          } else { Text("未找到图标").foregroundStyle(.secondary) }
          Spacer()
        } else {
          HStack(spacing: strip.spacing.gap) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
              tile(item).keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
          }.frame(maxWidth: .infinity)
        }
        if page.pages > 1 {
          Button { strip.turn(1) } label: {
            Image(systemName: "chevron.right").frame(width: 18, height: 30)
          }.keyboardShortcut(.rightArrow, modifiers: .command).disabled(page.page + 1 >= page.pages)
            .accessibilityLabel("下一页").panelHint("下一页（第 \(page.page + 1) 页，共 \(page.pages) 页）")
        }
        Divider().frame(height: 16).padding(.horizontal, 3)
        if strip.pinned {
          Button(action: strip.togglePin) {
            Image(systemName: "pin.fill").foregroundStyle(Color.studioAccent).frame(width: 20, height: 32)
          }.accessibilityLabel("取消固定").panelHint("取消固定")
        }
        Menu {
          Button("搜索收起的图标") { strip.beginSearch(reduced: quiet) }.keyboardShortcut("f")
          Button("刷新", action: strip.refresh).keyboardShortcut("r").disabled(strip.loading)
          Button(strip.pinned ? "取消固定" : "固定浮条", action: strip.togglePin).keyboardShortcut("p")
          BarSpacingMenu(strip: strip)
          Divider()
          Button("管理菜单栏…", action: strip.manage)
          Button("关闭浮条", action: strip.close).keyboardShortcut(.cancelAction)
        } label: { Image(systemName: "ellipsis").frame(width: 22, height: 30) }
          .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("更多操作").panelHint("浮条选项")
      }.frame(height: 36).buttonStyle(.plain)
      if caption {
        Text(status(rows)).font(.system(size: 11)).foregroundStyle(.secondary).help(status(rows))
          .lineLimit(1).truncationMode(.middle).frame(height: 24)
      }
    }
    .padding(.horizontal, 9).frame(width: strip.width)
    .menuBarGlass()
    .onChange(of: caption, initial: true) { _, value in strip.fitRibbon(caption: value) }
    .onChange(of: strip.width) { _, _ in strip.fitRibbon(caption: caption) }
    .onChange(of: strip.searchFocus) { _, _ in strip.fitRibbon(caption: caption) }
    .onExitCommand { strip.close() }
  }

  private func ribbonIcon(_ item: Target) -> some View {
    let selected = (hovered ?? focusedTile) == item.id || (strip.searchFocus != nil && strip.highlighted?.id == item.id)
    return HStack(spacing: 1) {
      if let glyph = glyphs[item.id] {
        Image(decorative: glyph, scale: 2).resizable().scaledToFit().frame(maxWidth: 32, maxHeight: 20)
      } else if let image = strip.icon(item) {
        let size: CGFloat = image.isTemplate || item.systemSymbol != nil ? 18 : 23
        Image(nsImage: image).resizable().scaledToFit().frame(width: size, height: size)
      } else {
        Text(String(item.name.prefix(1))).font(.system(size: 12, weight: .semibold))
          .frame(width: 20, height: 20).background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
      }
    }.frame(width: 32, height: 30)
      .background(Color.studioAccent.opacity(selected ? 0.11 : 0), in: RoundedRectangle(cornerRadius: 7))
      .foregroundStyle(selected ? Color.studioAccent : Color.primary).contentShape(Rectangle())
  }

  private func header(_ page: BarStripPage) -> some View {
    let groups = page.sections.filter { $0 != .privateItems }
    return HStack(spacing: 6) {
      if strip.searchFocus != nil {
        TextField("查找公开应用", text: $strip.query)
          .textFieldStyle(.roundedBorder).focused($focused)
          .onChange(of: strip.searchFocus, initial: true) { _, _ in focused = true }
          .onSubmit {
            if let item = strip.highlighted { strip.open(item, application: item.appOnly) }
          }
      } else if groups.count > 1 {
        Picker("切换公开分组", selection: Binding(get: { page.section }, set: { strip.choose($0) })) {
          ForEach(groups, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.segmented).frame(width: 112)
      } else {
        Label(strip.collapsedOnly ? "收起的图标" : "菜单栏", systemImage: "menubar.rectangle").padding(.leading, 4)
      }
      if strip.searchFocus == nil {
        Spacer(minLength: 0)
        tool("查找公开应用 ⌘F", "magnifyingglass") { strip.beginSearch(reduced: quiet) }
          .keyboardShortcut("f", modifiers: .command)
      } else if groups.count > 1 {
        tool("切换分组", "arrow.left.arrow.right") {
          if let other = groups.first(where: { $0 != page.section }) { strip.choose(other) }
        }
      }
      tool("刷新 ⌘R", "arrow.clockwise", action: strip.refresh)
        .keyboardShortcut("r", modifiers: .command).disabled(strip.loading)
      tool(strip.pinned ? "取消固定 ⌘P" : "固定工具条，保持显示 ⌘P",
           strip.pinned ? "pin.fill" : "pin", action: strip.togglePin)
        .keyboardShortcut("p", modifiers: .command)
        .buttonStyle(StripButton(active: strip.pinned))
        .accessibilityValue(strip.pinned ? "已固定" : "未固定")
      tool("关闭工具条 Esc", "xmark", action: strip.close).keyboardShortcut(.cancelAction)
    }
  }

  private func tool(_ name: String, _ symbol: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).frame(width: 28, height: 24)
    }.accessibilityLabel(name).panelHint(name)
  }

  @ViewBuilder private func icons(_ rows: [Target]) -> some View {
    if rows.isEmpty {
      HStack(spacing: 6) {
        if strip.loading {
          ProgressView().controlSize(.small).accessibilityHidden(true)
          Text("正在查找菜单栏项目")
        } else {
          Image(systemName: "square.grid.2x2").accessibilityHidden(true)
          Text(strip.query.isEmpty ? "暂无项目，点「管理」整理应用分组" : "没有匹配的公开应用")
        }
      }.frame(maxWidth: .infinity, minHeight: 46).bed(13)
    } else {
      HStack(spacing: strip.spacing.gap) {
        ForEach(rows) { item in
          let index = rows.firstIndex { $0.id == item.id } ?? 9
          if index < 9 {
            tile(item).keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
          } else { tile(item) }
        }
      }
    }
  }

  private func tile(_ item: Target) -> some View {
    let action = item.appOnly ? "打开应用" : "点按图标"
    let name = item.name + (item.detail.isEmpty ? "" : "（" + item.detail + "）")
    return Button {
      strip.open(item, application: item.appOnly)
    } label: {
      if strip.collapsedOnly { ribbonIcon(item) } else {
        VStack(spacing: 1) {
          Group {
            if let glyph = glyphs[item.id] {
              Image(decorative: glyph, scale: 2).resizable().scaledToFit()
            } else if let image = strip.icon(item) {
              Image(nsImage: image).resizable().scaledToFit()
            } else {
              Text(String(item.name.prefix(1))).font(.title3.weight(.semibold))
            }
          }.frame(width: 30, height: 30)
          Text(item.name).font(.system(size: 10, weight: .medium))
            .lineLimit(1).frame(width: 43)
        }.frame(width: 48, height: 50)
      }
    }
    .buttonStyle(StripButton(flat: strip.collapsedOnly, active: (hovered ?? focusedTile) == item.id || (strip.searchFocus != nil && strip.highlighted?.id == item.id)))
    .focused($focusedTile, equals: item.id)
    .accessibilityLabel(name).accessibilityHint(action)
    .accessibilityActions {
      if !item.appOnly {
        Button("打开应用") { strip.open(item, application: true) }
      }
    }
    .onHover { inside in
      if inside { hovered = item.id } else if hovered == item.id { hovered = nil }
    }
    .contextMenu {
      Text(name)
      if !item.appOnly {
        Button("点按图标") { strip.open(item, application: false) }
      }
      Button("打开应用") { strip.open(item, application: true) }
      Divider()
      BarSpacingMenu(strip: strip)
      Button("管理菜单栏…", action: strip.manage)
    }
  }

  private func actionTitle(_ item: Target) -> String {
    let detail = item.detail.isEmpty ? "" : "（" + item.detail + "）"
    return (item.appOnly ? "打开“" + item.name + "”" : "点按“" + item.name + "”菜单栏图标") + detail
  }

  private func status(_ rows: [Target]) -> String {
    if !strip.message.isEmpty { return strip.message }
    if strip.searchFocus == nil, let item = rows.first(where: { $0.id == (hovered ?? focusedTile) }) {
      let i = rows.firstIndex { $0.id == item.id } ?? 9
      if strip.collapsedOnly {
        return item.name + (item.appOnly ? "（打开应用）" : "") + (i < 9 ? "  ⌘" + String(i + 1) : "")
      }
      return (i < 9 ? "⌘" + String(i + 1) + "　" : "") + actionTitle(item)
    }
    if strip.loading { return "正在刷新…" }
    if strip.searchFocus != nil, !rows.isEmpty {
      return strip.highlighted.map { "↩ " + actionTitle($0) } ?? "列表已更新，请重新选择"
    }
    if rows.isEmpty { return "仅显示公开分组" }
    return "按 ⌘1–9 选择，右键查看更多操作"
  }

  private func footer(_ page: BarStripPage, _ rows: [Target]) -> some View {
    let hint = status(rows)
    return HStack(spacing: 5) {
      if page.pages > 1 {
        tool("上一页", "chevron.left") { strip.turn(-1) }
          .keyboardShortcut(.leftArrow, modifiers: .command).disabled(page.page <= 0)
        Text("\(page.page + 1)/\(page.pages)").monospacedDigit().fixedSize()
          .accessibilityLabel("第 \(page.page + 1) 页，共 \(page.pages) 页")
        tool("下一页", "chevron.right") { strip.turn(1) }
          .keyboardShortcut(.rightArrow, modifiers: .command).disabled(page.page + 1 >= page.pages)
      }
      Text(hint).lineLimit(1).frame(maxWidth: .infinity).help(hint)
      Button(action: strip.manage) {
        Text("管理").frame(width: 44, height: 24)
      }.accessibilityLabel("管理菜单栏").panelHint("打开七巧的菜单栏管理面板")
    }.font(.system(size: 11, weight: .medium, design: .rounded))
  }
}

private struct StripButton: ButtonStyle {
  var flat = false
  var active = false
  @ViewBuilder func makeBody(configuration: Configuration) -> some View {
    if flat { configuration.label.opacity(configuration.isPressed ? 0.6 : 1) }
    else {
      configuration.label
        .foregroundStyle(active ? Color.studioAccent : Color.primary)
        .background(Color.studioAccent.opacity(configuration.isPressed ? 0.18 : active ? 0.10 : 0),
          in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }
  }
}
