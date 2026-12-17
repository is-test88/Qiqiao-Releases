import SwiftUI

struct CycleProfileEditor: View {
  let model: Model
  let back: () -> Void
  @State private var exporting = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var session: CycleProfileSession { model.cycleProfile }

  private func setting<T>(_ key: WritableKeyPath<CycleAppearance, T>) -> Binding<T> {
    Binding(
      get: { session.value.appearance[keyPath: key] },
      set: { next in
        var appearance = session.value.appearance
        appearance[keyPath: key] = next
        session.select(appearance)
      })
  }

  private func cancel() {
    guard !session.busy else { return }
    if exporting {
      exporting = false
    } else if session.pending != nil {
      session.cancel()
    } else {
      back()
    }
  }

  var body: some View {
    Group {
      WorkspacePage {
        WorkspaceGroup("按住 ⌥ 选择，松开切换") { controls }
      }
    }
    .font(.system(size: 12)).foregroundStyle(Color.ink)
    .buttonStyle(ClayButton()).toggleStyle(ClaySwitch())
    .disabled(session.busy)
    .onExitCommand(perform: cancel)
    .onChange(of: session.pending) { _, pending in
      if pending != nil {
        exporting = false
        AccessibilityNotification.Announcement(warning).post()
      }
    }
    .onChange(of: feedback) { _, text in
      if !text.isEmpty { AccessibilityNotification.Announcement(text).post() }
    }
  }

  private var controls: some View {
    VStack(spacing: 16) {
      if session.damaged {
        damaged
      } else if let next = session.pending {
        comparison(next)
      } else if exporting {
        exportReview
      } else {
        settings
      }
    }
  }

  private var feedback: String {
    session.error.isEmpty ? session.message : session.error
  }

  private var returnButton: some View {
    Button(action: back) { Label("返回", systemImage: "chevron.left") }
      #if PREVIEW_FIXTURES
        .background(ManagementTarget(kind: .appearanceBack).allowsHitTesting(false))
      #endif
  }

  private var damaged: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        returnButton
        Label("窗口切换偏好无法读取", systemImage: "exclamationmark.triangle")
          .font(.headline).accessibilityAddTraits(.isHeader)
        Spacer()
      }
      VStack(alignment: .leading, spacing: 5) {
        Text("已保留原设置，暂停更改和导入导出。").fontWeight(.semibold)
        Text("请返回「切换例外」修复规则，或使用原版本的七巧恢复设置。")
      }.frame(maxWidth: .infinity, alignment: .leading).padding(10).bed(14)
    }
  }

  private func applicationsOnly(_ appearance: CycleAppearance) -> Bool {
    appearance.appsOnly || !model.catalog.trusted
  }

  @ViewBuilder private var settings: some View {
    let appearance = session.value.appearance
    let applications = applicationsOnly(appearance)
    HStack {
      returnButton

      if applications {
        Text("按应用切换，窗口状态和分组暂不生效").font(.caption)
      }
      Spacer()
      Button(action: { session.undo() }) {
        Label("撤销", systemImage: "arrow.uturn.backward")
      }.disabled(!session.undoAvailable).panelHint("撤销上一次设置更改")
      Button("恢复默认…") { session.requestReset() }
        .accessibilityHint("预览将被清除的例外和要恢复的切换偏好")
    }
    HStack(spacing: 12) {
      Label("浮窗主题", systemImage: "paintpalette").frame(width: 80, alignment: .leading)
      ClaySegments(values: CycleTheme.allCases, selection: setting(\.theme)) { $0.label }
        .accessibilityElement(children: .contain).accessibilityLabel("浮窗主题")

    }.clayRow()
    HStack(spacing: 16) { behavior; Spacer() }.clayRow()
    HStack(spacing: 12) {
      Label("显示延迟", systemImage: "timer").frame(width: 80, alignment: .leading)
      ClaySegments(values: CycleDelay.allCases, selection: setting(\.delay)) { $0.label }
        .accessibilityElement(children: .contain).accessibilityLabel("浮窗显示延迟")
        .panelHint("延迟浮窗出现的时间，方便快速切换")
      let position = appearance.desktopScope.label
      let state = appearance.windowScope.label
      let summary = applications ? position : position + " · " + state
      let hint = "屏幕位置适用于应用和窗口。窗口状态仅用于按窗口切换。主面板筛选不变。"
      Menu {
        Menu("屏幕位置 · " + position) {
          CycleDesktopChoices(scope: setting(\.desktopScope))
        }
        Menu("窗口状态 · " + state + (applications ? "（暂不生效）" : "")) {
          CycleScopeChoices(scope: setting(\.windowScope), applications: applications)
        }
      } label: {
        Label("范围 · " + summary, systemImage: "line.3.horizontal.decrease.circle")
          .lineLimit(1).frame(minWidth: 132, alignment: .leading)
      }.clayMenu().fixedSize()
        .accessibilityLabel("快捷切换的屏幕位置与窗口状态")
        .accessibilityValue(summary)
        .accessibilityHint(hint).help(hint)
    }.clayRow()
    HStack {
      Menu {
        CyclePointerChoices(mode: setting(\.pointer))
      } label: {
        Text("指针跟随 · " + appearance.pointer.label).lineLimit(1)
      }.clayMenu().fixedSize()
        .accessibilityLabel("指针跟随焦点")
        .accessibilityValue(appearance.pointer.label)
        .accessibilityHint(CyclePointerChoices.hint)
        .help(CyclePointerChoices.hint)
      if session.busy {
        ProgressView().controlSize(.small).accessibilityLabel("正在处理配置文件")
      }
      let note =
        reduceMotion && session.value.appearance.animated
        ? "系统已减少动态效果。"
        : "当前有 \(session.value.rules.items.count) 条例外。"
      status(note + "导出文件会明文保存应用名和标题关键词。")
      Button(action: { session.chooseFile() }) {
        Label("导入…", systemImage: "square.and.arrow.down")
      }.accessibilityHint("选取文件后先对照设置，确认后才会替换")
      Button(action: { exporting = true }) {
        Label("导出…", systemImage: "square.and.arrow.up")
      }.accessibilityHint("导出前可查看将以明文保存的内容")
    }.frame(minHeight: 32)
  }

  @ViewBuilder private var behavior: some View {
      Toggle("动效", isOn: setting(\.animated)).fixedSize()
        .help("系统开启「减少动态效果」时优先遵循系统设置")
      let hint = applicationsOnly(session.value.appearance) ? "已保留设置，按应用切换时暂不生效" : "按当前排序将同一应用的窗口相邻显示"
      Toggle("同应用窗口放在一起", isOn: setting(\.grouped)).fixedSize()
        .help(hint).accessibilityHint(hint)
  }

  private func status(_ hint: String) -> some View {
    let text = feedback.isEmpty ? hint : feedback
    return Text(text).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
      .foregroundStyle(session.error.isEmpty ? Color.ink : Color.clayDetail)
      .help(text).accessibilityLabel(text)
  }

  private var warning: String {
    session.resetting ? "恢复默认会清空全部切换例外" : "导入会替换当前切换偏好和全部例外"
  }

  @ViewBuilder private func comparison(_ next: CycleProfile) -> some View {
    HStack {
      Label(warning, systemImage: "exclamationmark.triangle").font(.headline)
        .accessibilityAddTraits(.isHeader)
      Spacer()
      Text("快捷键不变，新例外适用于所有组合")
    }
    HStack(spacing: 10) {
      details("当前", session.value)
      details(session.resetting ? "恢复后" : "导入后", next)
    }
    HStack {
      status("请核对应用名和标题关键词，导出时会明文保存。滚动可看全部。")
      Button(session.resetting ? "恢复并清空例外" : "确认替换", role: .destructive) {
        session.confirm()
      }.accessibilityHint(warning)
      Button("取消", action: cancel).buttonStyle(ClayButton(primary: true))
    }
  }

  @ViewBuilder private var exportReview: some View {
    HStack {
      Label("导出明文配置", systemImage: "lock.open").font(.headline)
        .accessibilityAddTraits(.isHeader)
      Spacer()
      Text("应用名称、应用标识和标题关键词均可被读取。")
    }
    details("将要导出", session.value)
    HStack {
      Text("请保存在可信位置。导入不改变快捷键开关，已开启时按新例外生效。")
      Spacer()
      Button("取消", action: cancel)
      Button("选择保存位置…") {
        exporting = false
        session.exportFile()
      }.buttonStyle(ClayButton(primary: true))
    }
  }

  private func details(_ title: String, _ profile: CycleProfile) -> some View {
    let appearance = profile.appearance
    let rules = profile.rules.items
    let fallback = !appearance.appsOnly && !model.catalog.trusted
    let heading = "\(title) · \(rules.count) 条例外"
    return VStack(alignment: .leading, spacing: 4) {
      Text(heading).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
      ClayScroll {
        VStack(alignment: .leading, spacing: 2) {
          Text(
            "\(appearance.theme.label) · \(appearance.delay.label) · 动效\(appearance.animated ? "开" : "关")"
          )
          Text("指针跟随焦点 · " + appearance.pointer.label)
            .help(CyclePointerChoices.hint).accessibilityHint(CyclePointerChoices.hint)
          Text(layout(appearance))
          VStack(alignment: .leading, spacing: 2) {
            Text("配置排序 · " + profile.order.label(applications: appearance.appsOnly))
            if fallback {
              Text("当前按应用切换 · " + profile.order.label(applications: true))
            }
          }
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityElement(children: .combine)
          Text("屏幕位置 · " + appearance.desktopScope.label)
          if appearance.desktopScope != .all {
            Text(
              applicationsOnly(appearance)
                ? CycleDesktopChoices.appHint : CycleDesktopChoices.windowHint
            )
            .fixedSize(horizontal: false, vertical: true)
            if appearance.desktopScope == .offScreen {
              Text(CycleDesktopChoices.offScreenHint).fixedSize(horizontal: false, vertical: true)
            }
          }
          Text("窗口状态 · " + appearance.windowScope.label)
          Text("同应用窗口放在一起 · " + (appearance.grouped ? "开" : "关"))
          if applicationsOnly(appearance) {
            Text("按应用切换时，窗口状态和分组暂不生效，屏幕位置仍有效。")
          }
          ForEach(rules) { rule in
            Divider()
            Text(verbatim: describe(rule)).fixedSize(horizontal: false, vertical: true)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.accessibilityElement(children: .contain).accessibilityLabel(heading + "，切换偏好和例外详情")
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clayRow()
  }

  private func layout(_ value: CycleAppearance) -> String {
    let style =
      switch value.style {
      case .detail: "完整列表"
      case .title: value.appsOnly ? "仅应用名称" : "仅标题"
      case .icon: "仅图标"
      }
    let size =
      switch value.size {
      case .compact: "紧凑"
      case .regular: "标准"
      case .large: "大"
      }
    return [value.appsOnly ? "应用优先" : "窗口优先", style, size].joined(separator: " · ")
  }

  private func describe(_ rule: CycleRule) -> String {
    let action = rule.pause ? "让出快捷键" : "排除"
    let target = rule.bundle.isEmpty ? "所有应用" : "\(rule.name)（\(rule.bundle)）"
    let keyword = rule.title.isEmpty ? "" : " · 标题包含「\(rule.title)」"
    return action + " · " + target + keyword
  }
}
