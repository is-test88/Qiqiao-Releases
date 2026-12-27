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
      // Keep the confirmation buttons outside the independently scrolling reviews.
      if session.pending != nil || exporting {
        controls.padding(16).workspaceSurface().padding(4)
      } else {
        WorkspacePage { controls.padding(16).workspaceSurface() }
      }
    }
    .font(WorkspaceType.row).foregroundStyle(Color.ink)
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
        Label("无法读取窗口切换设置", systemImage: "exclamationmark.triangle")
          .font(.headline).accessibilityAddTraits(.isHeader)
        Spacer()
      }
      VStack(alignment: .leading, spacing: 5) {
        Text("已保留原设置，暂停更改和导入导出。").fontWeight(.semibold)
        Text("请返回「切换例外」修复规则，或使用原版本的七巧恢复设置。")
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func usesWindowFilters(_ appearance: CycleAppearance) -> Bool {
    appearance.usesWindowFilters(authorized: model.catalog.trusted, bindings: model.shortcut.cycleBindings)
  }

  @ViewBuilder private var settings: some View {
    let appearance = session.value.appearance
    let showWindowFilters = usesWindowFilters(appearance)
    HStack {
      returnButton
      Spacer()
      Button(action: { session.undo() }) {
        Label("撤销", systemImage: "arrow.uturn.backward")
      }.disabled(!session.undoAvailable).panelHint("撤销上一次设置更改")
      Button("恢复默认…") { session.requestReset() }
        .panelHint("确认后将恢复默认设置并清空切换例外。")
    }
    HStack(spacing: 12) {
      Text("浮窗主题").fixedSize()
      ClaySegments(values: CycleTheme.allCases, selection: setting(\.theme)) { $0.label }
        .accessibilityElement(children: .contain).accessibilityLabel("浮窗主题")
    }
    HStack(spacing: 12) {
      Text("显示延时").fixedSize()
      ClaySegments(values: CycleDelay.allCases, selection: setting(\.delay)) { $0.label }
        .accessibilityElement(children: .contain).accessibilityLabel("显示延时")
        .panelHint("快速切换时可跳过浮窗。")
    }
    HStack(spacing: 32) {
      StudioToggleRow("切换动效", isOn: setting(\.animated))
        .panelHint("优先遵循系统的「减少动态效果」设置。")
      if showWindowFilters {
        StudioToggleRow("按应用分组", isOn: setting(\.grouped))
          .panelHint("按窗口切换时，将同一应用的窗口排在一起。")
      }
    }
    HStack(spacing: 12) {
      Text("显示范围")
      Picker("屏幕位置", selection: setting(\.desktopScope)) {
        ForEach(DesktopScope.allCases, id: \.self) { Text($0.label).tag($0) }
      }.labelsHidden().fixedSize().panelHint(appearance.desktopScope.hint)
      if showWindowFilters {
        Picker("窗口状态", selection: setting(\.windowScope)) {
          ForEach(WindowScope.allCases, id: \.self) { Text($0.label).tag($0) }
        }.labelsHidden().fixedSize().panelHint("仅用于按窗口切换的快捷键")
      }
      Spacer(minLength: 4)
      Picker("指针跟随焦点", selection: setting(\.pointer)) {
        ForEach(CyclePointerMode.allCases, id: \.self) { Text($0.label).tag($0) }
      }.fixedSize().panelHint(CyclePointerChoices.hint)
    }.frame(minHeight: 28)
    HStack {
      if session.busy {
        ProgressView().controlSize(.small).accessibilityLabel("正在处理设置文件")
      }
      status(reduceMotion && appearance.animated ? "系统已开启减少动态效果" : "")
      Button("导入设置…") { session.chooseFile() }
        .fixedSize().panelHint("先核对设置和例外，确认后替换。")
      Button("导出设置…") { exporting = true }
        .fixedSize().panelHint("文件会明文保存应用名称、标识和标题关键词。")
    }.frame(minHeight: 32)
  }

  private func status(_ hint: String) -> some View {
    let text = feedback.isEmpty ? hint : feedback
    return Text(text).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
      .foregroundStyle(session.error.isEmpty ? Color.ink : Color.clayDetail)
      .help(text).accessibilityLabel(text)
  }

  private var warning: String {
    session.resetting ? "恢复默认会清空全部切换例外" : "导入会替换当前切换设置和全部例外"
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
      status("请核对应用名称和标题关键词。")
      Button(session.resetting ? "恢复并清空例外" : "替换设置和例外", role: .destructive) {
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
      Text("请保存在可信位置，分享前请检查内容。")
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
    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(title).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
        Spacer()
        Text("\(rules.count) 条例外").foregroundStyle(Color.studioDetail)
      }
      ClayScroll {
        VStack(alignment: .leading, spacing: 6) {
          LabeledContent("浮窗主题", value: appearance.theme.label)
          LabeledContent("显示延时", value: appearance.delay.label)
          LabeledContent("切换动效", value: appearance.animated ? "开" : "关")
          LabeledContent("指针跟随焦点", value: appearance.pointer.label)
            .panelHint(CyclePointerChoices.hint)
          LabeledContent("切换对象", value: appearance.appsOnly ? "应用" : "窗口")
          LabeledContent("切换器样式", value: appearance.style.label(applications: appearance.appsOnly))
          LabeledContent("大小", value: appearance.size.label)
          LabeledContent("排序方式", value: profile.order.label(applications: appearance.appsOnly))
          if fallback {
            LabeledContent("当前按应用切换", value: profile.order.label(applications: true))
          }
          LabeledContent("屏幕位置", value: appearance.desktopScope.label)
            .panelHint(appearance.desktopScope.hint)
          LabeledContent("窗口状态", value: appearance.windowScope.label)
          LabeledContent("按应用分组", value: appearance.grouped ? "开" : "关")
          if !usesWindowFilters(appearance) {
            Text("按应用切换时，窗口状态和分组暂不生效。")
              .font(WorkspaceType.detail).foregroundStyle(Color.studioDetail)
          }
          ForEach(rules) { rule in
            Divider()
            Text(verbatim: describe(rule)).fixedSize(horizontal: false, vertical: true)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.accessibilityElement(children: .contain).accessibilityLabel(title + "的切换设置和例外")
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private func describe(_ rule: CycleRule) -> String {
    let target = rule.bundle.isEmpty ? "所有应用" : "\(rule.name)（\(rule.bundle)）"
    if rule.pause { return "\(target) 位于前台时让出快捷键" }
    if rule.title.isEmpty { return "排除 \(target)" }
    return "排除 \(target) 中标题包含「\(rule.title)」的窗口"
  }
}
