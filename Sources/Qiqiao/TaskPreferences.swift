import SwiftUI

struct CapturePreferences: View {
  @Bindable var model: Model
  @State private var issue = ""
  @State private var choosing = false
  private var quick: QuickDestination { model.quickDestination }

  var body: some View {
    WorkspaceGroup("快速保存", target: .saving) {
      StudioRow(
        "标注后快速保存到",
        quick.folder.map {
          $0.name + (quick.remembered ? " · 已记住" : " · 仅本次运行")
        } ?? "未选择文件夹"
      ) {
        Button(quick.folder == nil ? "选择文件夹…" : "更改文件夹…") { choose() }
          .disabled(choosing || quick.busy || model.busy)
          .panelHint("在截图编辑器中按 ⇧⌘S 保存到此处")
      }
      if !issue.isEmpty || quick.needsReview {
        Text(issue.isEmpty ? "请重新确认保存位置" : issue).foregroundStyle(Color.studioAccent)
      }
    }.task {
      do { try await quick.load() } catch is CancellationError {} catch { issue = "无法读取保存位置，请重新选择" }
    }
  }

  private func choose() {
    guard !choosing, !quick.busy, let (url, remember) = quick.pickDirectory(),
      model.configuring, model.tab == .capture
    else { return }
    choosing = true
    let previous = quick.folder
    Task {
      defer { choosing = false }
      do {
        let value = try await QuickDestination.makeChoice(url)
        guard previous == quick.folder, model.configuring, model.tab == .capture else {
          issue = "保存位置已变化，请重新选择"
          return
        }
        try await quick.set(value, remember: remember)
        issue = ""
      } catch { issue = "未能更新保存位置，请重新选择" }
    }
  }
}

struct SwitchPreferences: View {
  let model: Model
  let manage: () -> Void
  @AppStorage("cycle.windowImages.v1") private var thumbnails = false
  @State private var profile = try? CycleAppearance.checked(.standard)
  @State private var access = DesktopAccess.resolve(
    sandboxed: AppEnvironment.sandboxed, authorized: AXIsProcessTrusted())
  @AppStorage(CycleOrder.key) private var order = CycleOrder.front.rawValue

  private func binding<T>(_ field: WritableKeyPath<CycleAppearance, T>, _ value: T) -> Binding<T> {
    Binding(
      get: { profile?[keyPath: field] ?? value },
      set: { newValue in
        guard var current = try? CycleAppearance.checked(.standard) else {
          profile = nil
          return
        }
        current[keyPath: field] = newValue
        current.save()
        profile = current
        NotificationCenter.default.post(name: CycleOrder.changed, object: nil)
      })
  }

  var body: some View {
    let keys = model.shortcut
    VStack(alignment: .leading, spacing: 14) {
      WorkspaceGroup("循环切换", target: .cycle) {
        if let profile {
          CycleStyleChooser(
            style: binding(\.style, .detail), apps: profile.appsOnly || access != .controls)
        }
        if profile?.style == .detail && profile?.appsOnly == false && access == .controls {
          Toggle("显示窗口缩略图", isOn: $thumbnails)
            .panelHint("需要屏幕录制权限，仅在切换时预览可见窗口。")
        }
        StudioRow("用 ⌥ Tab 切换", keys.cyclePaused ? "已为当前应用暂停" : "按住 ⌥ 连按 Tab，松开切换，Esc 取消") {
          if keys.cycleRulesDamaged {
            Button("修复切换例外…") {
              manage()
              model.cycleRules.open()
            }
          } else if keys.cycleConflict {
            Button("快捷键冲突 · 重试") { keys.setCycling(true) }
          }
          if !keys.cycleRulesDamaged && !keys.cycleConflict {
            Button("查找窗口") { model.runFromPreferences(.windows) }
          }
          Toggle("⌥ Tab 循环切换", isOn: Binding(get: { keys.cycleRequested }, set: keys.setCycling))
            .labelsHidden().panelHint("按住 ⌥ 连按 Tab，松开切换，Esc 取消")
        }
        if access != .controls {
          StudioRow(access == .sandbox ? "当前仅切换应用" : "允许辅助功能后，可切换到具体窗口",
            access == .sandbox ? "恢复窗口和查找标签页需在原应用中操作。" : nil) {
            if access != .sandbox { AccessibilitySettingsButton() }
          }
        }
      }.onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in
        access = DesktopAccess.resolve(
          sandboxed: AppEnvironment.sandboxed, authorized: AXIsProcessTrusted())
      }
      if let profile {
        let apps = profile.appsOnly || access != .controls
        WorkspaceGroup("切换范围与顺序", target: .order) {
          if access == .controls {
            StudioRow("切换对象") {
              Picker("切换对象", selection: binding(\.appsOnly, false)) {
                Text("窗口").tag(false)
                Text("应用").tag(true)
              }.labelsHidden().pickerStyle(.segmented).frame(width: 188)
            }
            Divider()
          }
          StudioRow("显示范围", profile.desktopScope.hint) {
            Picker("屏幕位置", selection: binding(\.desktopScope, .all)) {
              ForEach(DesktopScope.allCases, id: \.self) { Text($0.label).tag($0) }
            }.labelsHidden()
            if !apps {
              Picker("窗口状态", selection: binding(\.windowScope, .all)) {
                ForEach(WindowScope.allCases, id: \.self) { Text($0.label).tag($0) }
              }.labelsHidden()
            }
          }
          Divider()
          StudioRow("排序方式") {
            Picker(
              "排序方式",
              selection: Binding(
                get: {
                  let current = CycleOrder.resolve(order)
                  return apps && current == .title ? .name : current
                },
                set: { next in
                  order = next.rawValue
                  NotificationCenter.default.post(name: CycleOrder.changed, object: nil)
                })
            ) {
              ForEach(CycleOrder.allCases, id: \.self) { item in
                if item != .title || !apps { Text(item.label(applications: apps)).tag(item) }
              }
            }.labelsHidden()
          }
          if !apps {
            StudioRow("同一应用的窗口放在一起") {
              Toggle("按应用分组", isOn: binding(\.grouped, false)).labelsHidden()
            }
          }
        }.onReceive(NotificationCenter.default.publisher(for: CycleOrder.changed)) { _ in
          self.profile = try? CycleAppearance.checked(.standard)
        }
      } else {
        Button("切换配置异常，打开高级设置…") {
          manage()
          model.cycleProfile.open()
        }
      }
    }
  }
}
