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
  @State private var expanded = false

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
        if rules.items.count > WindowResults.summaryLimit { expanded = true }
        if mode == .title { phrase = "" }
        message = ""
      }
    } catch {
      message = error.localizedDescription
    }
  }

  var body: some View {
    VStack(spacing: 12) {
      HStack {
        Button(action: close) { Label("返回", systemImage: "chevron.left") }
          .buttonStyle(ClayButton())
        Spacer(minLength: 12)
        if !damaged {
          ClaySegments(values: Mode.allCases, selection: $mode) { $0.rawValue }
            .accessibilityElement(children: .contain).accessibilityLabel("例外类型")
            .panelHint(hint)
        }
      }
      if damaged {
        recovery
      } else {
        if mode == .title && AppEnvironment.sandboxed {
          Text("当前仅支持按应用排除，已有的标题例外会保留。")
            .foregroundStyle(Color.studioDetail).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        } else {
          HStack(spacing: 12) {
            applicationMenu
            if mode == .title {
              TextField("标题包含的文字", text: $phrase).textFieldStyle(.plain)
                .accessibilityLabel("窗口标题包含的文字")
                .onSubmit(add).padding(.horizontal, 10).frame(height: 28).bed(11)
            }
            Button("添加例外", action: add).buttonStyle(ClayButton(primary: true))
              .fixedSize().disabled(!canAdd).panelHint(hint)
          }
        }
        if !message.isEmpty {
          Text(message).foregroundStyle(Color.clayWarning).frame(maxWidth: .infinity, alignment: .leading)
        } else if mode == .title && applicationsOnly && !AppEnvironment.sandboxed {
          Text("按应用切换时，标题例外暂不生效。").foregroundStyle(Color.studioDetail)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        entries.frame(maxHeight: .infinity, alignment: .top)
      }
    }
    .padding(16).workspaceSurface().padding(4).foregroundStyle(Color.ink)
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
          byName[choice.name]?.count == 1 ? choice.name : "\(choice.name)（\(choice.bundle)）"
        Button(text) {
          app = choice
          message = ""
        }
      }
    } label: {
      Text(app?.name ?? (mode == .title ? "所有应用" : "选择运行中的应用"))
        .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
    }.clayMenu().help(app?.bundle ?? hint)
  }

  @ViewBuilder private var entries: some View {
    if !rules.items.isEmpty {
      ClayScroll {
        LazyVStack(spacing: 4) {
          let visible = WindowResults.visible(rules.items, expanded: expanded)
          ForEach(visible, id: \.id) { rule in
            let name = rule.bundle.isEmpty ? "所有应用" : rule.name.isEmpty ? rule.bundle : rule.name
            let label =
              rule.pause ? "在前台时让出快捷键" : rule.title.isEmpty ? "排除应用" : "标题包含「" + rule.title + "」"
            HStack {
              Text(name).font(.headline).lineLimit(1).truncationMode(.middle)
                .help([name, rule.bundle].filter { !$0.isEmpty }.joined(separator: "\n"))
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
            }.padding(.vertical, 4)
          }
          if visible.count < rules.items.count {
            Button("显示更多") { expanded = true }.accessibilityLabel("显示全部切换例外")
          }
        }
      }
    }
  }

  private var recovery: some View {
    VStack(spacing: 12) {
      Text("无法读取切换例外。清空后，原有的排除和让出快捷键设置无法恢复。")
        .multilineTextAlignment(.center)
      if confirming {
        HStack {
          Button("取消") { confirming = false }.buttonStyle(ClayButton(primary: true))
          Button("清空全部切换例外", role: .destructive) {
            confirming = false
            reset()
          }.buttonStyle(ClayButton())
        }
      } else {
        Button("清空切换例外…") { confirming = true }.buttonStyle(ClayButton())
      }
    }.frame(maxWidth: .infinity, minHeight: 130)
  }
}
