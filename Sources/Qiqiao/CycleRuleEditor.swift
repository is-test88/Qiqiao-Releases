import SwiftUI

struct CycleRuleEditor: View {
  @Binding var rules: CycleRules
  let damaged: Bool
  let close: () -> Void
  let reset: () -> Void

  private enum Mode: String, CaseIterable {
    case application = "排除应用"
    case title = "排除标题"
    case pause = "让出快捷键"
  }

  private struct AppChoice {
    let bundle: String
    let name: String
  }

  @State private var mode = Mode.application
  @State private var app: AppChoice?
  @State private var phrase = ""
  @State private var message = ""
  @State private var confirming = false
  @State private var applicationsOnly = true

  private var hint: String {
    switch mode {
    case .application: "从所有切换组合排除此应用，仍可用系统切换器打开。"
    case .pause: "仅当此应用位于前台时让出所有切换组合，应用仍会出现在切换列表中。"
    case .title:
      applicationsOnly
        ? "当前按应用切换，标题规则不生效。仅可读取窗口标题时按包含的文字匹配。"
        : "仅排除标题中含所填文字的窗口。按字面匹配，不支持通配符。"
    }
  }

  private var canAdd: Bool {
    guard !damaged else { return false }
    if mode == .title { return !phrase.isEmpty && !AppEnvironment.sandboxed }
    return app != nil
  }

  private func add() {
    guard canAdd else { return }
    if mode == .title {
      guard phrase == phrase.trimmingCharacters(in: .whitespacesAndNewlines),
        phrase.rangeOfCharacter(from: .controlCharacters) == nil
      else {
        message = "标题文字不能有首尾空白或控制字符"
        return
      }
    }
    let rule = CycleRule(
      bundle: app?.bundle ?? "", name: app?.name ?? "",
      title: mode == .title ? phrase : "", pause: mode == .pause)
    do {
      var next = rules
      try next.add(rule)
      rules = next
      // A rejected save must not clear the draft or report success.
      if rules.items.contains(where: { $0.id == rule.id }) {
        if mode == .title { phrase = "" }
        message = ""
      }
    } catch {
      message = error.localizedDescription
    }
  }

  @Environment(\.studio) private var studio

  var body: some View {
    VStack(spacing: 7) {
      HStack {
        Label("所有切换组合的例外", systemImage: "slider.horizontal.3").font(.headline)
        Spacer()
        if !damaged {
          ClaySegments(values: Mode.allCases, selection: $mode) { $0.rawValue }
            .frame(width: 280)
          Spacer()
        }
        Button("完成", action: close).buttonStyle(ClayButton(primary: true))
      }
      if damaged {
        recovery
      } else {
        HStack {
          applicationMenu
          if mode == .title && !AppEnvironment.sandboxed {
            TextField("标题包含的文字", text: $phrase).textFieldStyle(.plain)
              .accessibilityLabel("窗口标题包含的文字")
              .onSubmit(add).padding(.horizontal, 10).frame(height: 28).bed(11)
          } else {
            Text(mode == .title ? "此版本只能按应用排除" : app?.bundle ?? "请选择运行中的应用")
              .font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
          }
          Button("添加", action: add).buttonStyle(ClayButton()).disabled(!canAdd)
        }
        entries.frame(height: studio ? nil : 78).frame(maxHeight: studio ? .infinity : nil, alignment: .top)
        Text(message.isEmpty ? hint : message).font(.system(size: 12))
          .lineLimit(1).truncationMode(.tail).help(message.isEmpty ? hint : message)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(.horizontal, 12).padding(.vertical, studio ? 14 : 0)
      .background(studio ? Color.studioPanel : .clear, in: RoundedRectangle(cornerRadius: 12))
      .foregroundStyle(Color.ink)
    .onAppear {
      #if PREVIEW_FIXTURES
        if CommandLine.arguments.contains("--fixtures") {
          applicationsOnly = AppEnvironment.sandboxed
          if CommandLine.arguments.contains("--rules-title") { mode = .title }
          if CommandLine.arguments.contains("--rules-pause") { mode = .pause }
          return
        }
      #endif
      applicationsOnly = AppEnvironment.sandboxed || CycleAppearance.load().appsOnly || !AXIsProcessTrusted()
    }
    .onChange(of: mode) { message = "" }
    .onChange(of: phrase) { message = "" }
  }

  private var choices: [AppChoice] {
    #if PREVIEW_FIXTURES
    if CommandLine.arguments.contains("--fixtures") {
      return [
        AppChoice(bundle: "demo.notes", name: "示例笔记"),
        AppChoice(bundle: "demo.draw", name: "示例绘图"),
      ]
    }
    #endif
    var seen = Set<String>()
    return NSWorkspace.shared.runningApplications.compactMap { app -> AppChoice? in
      guard app.activationPolicy == .regular, !app.isTerminated, app.processIdentifier != getpid(),
        let id = app.bundleIdentifier, !id.isEmpty, seen.insert(id.lowercased()).inserted
      else { return nil }
      return AppChoice(bundle: id, name: app.localizedName ?? id)
    }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  private var applicationMenu: some View {
    Menu {
      if mode == .title {
        Button("所有应用") {
          app = nil
          message = ""
        }
        Divider()
      }
      let running = choices
      if running.isEmpty { Text("没有可选的运行中应用") }
      let byName = Dictionary(grouping: running, by: \.name)
      ForEach(running, id: \.bundle) { choice in
        let text =
          byName[choice.name]?.count == 1 ? choice.name : choice.name + " · " + choice.bundle
        Button(text) {
          app = choice
          message = ""
        }
      }
    } label: {
      Text(app?.name ?? (mode == .title ? "所有应用" : "选择应用"))
        .lineLimit(1).truncationMode(.middle).frame(width: 130, alignment: .leading)
    }.clayMenu().disabled(mode == .title && AppEnvironment.sandboxed)
  }

  @ViewBuilder private var entries: some View {
    if rules.items.isEmpty {
      Text("尚未添加规则").frame(maxWidth: .infinity).clayRow()
    } else {
      ClayScroll {
        LazyVStack(spacing: 4) {
          ForEach(rules.items, id: \.id) { rule in
            let name = rule.bundle.isEmpty ? "所有应用" : rule.name.isEmpty ? rule.bundle : rule.name
            let label =
              rule.pause ? "前台暂停所有组合" : rule.title.isEmpty ? "排除应用" : "标题包含「" + rule.title + "」"
            HStack {
              Text(name).font(.headline).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 158, alignment: .leading).help(rule.bundle)
              Text(label).lineLimit(1).truncationMode(.middle).help(label)
              if !rule.title.isEmpty && applicationsOnly {
                Text("按应用切换时无效").font(.caption).fixedSize()
              }
              Spacer(minLength: 0)
              Button("移除") {
                var next = rules
                next.remove(rule.id)
                rules = next
                message = ""
              }.buttonStyle(ClayButton()).accessibilityLabel("移除 " + name + " " + label).panelHint("移除 " + name + " " + label)
            }.clayRow()
          }
        }
      }
    }
  }

  private var recovery: some View {
    VStack(spacing: 12) {
      Text("无法读取切换规则，可能由更高版本创建。清空后，原有排除和让出快捷键的规则无法恢复。")
        .multilineTextAlignment(.center)
      if confirming {
        HStack {
          Button("取消") { confirming = false }.buttonStyle(ClayButton())
          Button("确认清空全部切换规则") {
            confirming = false
            reset()
          }.buttonStyle(ClayButton(primary: true))
        }
      } else {
        Button("清空切换规则…") { confirming = true }.buttonStyle(ClayButton())
      }
    }.frame(maxWidth: .infinity).clayRow().frame(height: 130)
  }
}
