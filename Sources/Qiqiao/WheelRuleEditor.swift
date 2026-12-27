import SwiftUI
import UniformTypeIdentifiers

struct WheelRuleEditor: View {
  @Binding var rules: WheelRules
  @Binding var names: [String: String]
  let global: WheelProfile
  let onClose: () -> Void

  @State private var selected: String?
  @State private var drafts: [String: WheelProfile] = [:]
  @State private var feedback = ""
  @State private var targeted = false
  @State private var anchor = NSView()
  @State private var picker: NSOpenPanel?

  private struct Owner: NSViewRepresentable {
    let anchor: NSView
    func makeNSView(context: Context) -> NSView { anchor }
    func updateNSView(_ view: NSView, context: Context) {}
  }

  private enum Mode: String, CaseIterable {
    case inherit = "沿用默认"
    case system = "系统原样"
    case custom = "独立设置"
  }

  private var ids: [String] { rules.entries.keys.sorted() }
  private var current: String? {
    if let selected, rules.entries[selected] != nil { return selected }
    return ids.first
  }

  var body: some View {
    VStack(spacing: 10) {
      HStack {
        Label("滚轮应用规则", systemImage: "computermouse").font(.headline)
        Spacer()
        Text("按前台应用切换").font(.system(size: 12))
        Button("完成", action: onClose).keyboardShortcut(.cancelAction).buttonStyle(ClayButton(primary: true))
          .keyboardShortcut(.defaultAction)
      }
      HStack {
        Toggle("白名单模式", isOn: $rules.allowlist).toggleStyle(ClaySwitch())
        Spacer()
        Text(rules.allowlist ? "未列出的应用使用系统滚动" : "未列出的应用沿用设备或全局设置")
          .font(.system(size: 12))
      }.clayRow()
      HStack(spacing: 12) {
        runningMenu
        Button("选择应用…", action: choose).buttonStyle(ClayButton())
          .disabled(picker != nil)
        Spacer()
        Label(targeted ? "松开以添加" : "也可拖入 .app", systemImage: "plus.rectangle.on.folder")
          .font(.system(size: 12))
      }
      if let id = current {
        HStack(spacing: 12) {
          Menu {
            ForEach(ids, id: \.self) { item in
              Button {
                selected = item
                feedback = ""
              } label: {
                Label(displayName(item), systemImage: id == item ? "checkmark" : "app")
              }
            }
          } label: {
            Text(displayName(id)).lineLimit(1).truncationMode(.middle)
          }.clayMenu().panelHint(displayName(id) + "（" + id + "）").accessibilityLabel("当前应用，" + displayName(id))
          Text("共 \(ids.count) 项").font(.caption).fixedSize()
          Button("移除") {
            drafts[id] = nil
            names[id] = nil
            rules.remove(id)
            selected = ids.first
            feedback = "已移除规则，应用将按上方的白名单设置滚动"
          }.buttonStyle(ClayButton()).accessibilityLabel("移除规则 " + id).panelHint("移除规则 " + id)
        }
        ClaySegments(values: Mode.allCases, selection: mode(id)) { $0.rawValue }
        details(id).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        VStack(spacing: 10) {
          Image(systemName: "macwindow.badge.plus").font(.system(size: 28))
          Text("添加应用，单独设置滚轮手感").font(.headline)
          Text("可以保留全局设置，也可以让特定应用使用系统滚动。").font(.system(size: 12))
        }.frame(maxWidth: .infinity, maxHeight: .infinity).bed(16)
      }
      Text(feedback.isEmpty ? "开启增强后规则生效，改动自动保存。" : feedback)
        .font(.system(size: 12)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)

    }
    .padding(20).frame(width: 600, height: 420)
    .foregroundStyle(Color.ink)
    .background {
      RoundedRectangle(cornerRadius: 24, style: .continuous)
        .fill(Color.studioPanel)
        .overlay(
          RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(
              targeted ? Color.honey : Color.clayRim.opacity(0.85), lineWidth: targeted ? 4 : 2)
        )
        .background(Owner(anchor: anchor).frame(width: 0, height: 0))
    }
    .dropDestination(for: URL.self) { urls, _ in
      guard picker == nil else { return false }
      return add(urls)
    } isTargeted: {
      targeted = $0
    }
    .onExitCommand(perform: onClose)
    .onDisappear {
      let open = picker
      picker = nil
      open?.cancel(nil)
    }
  }

  private func displayName(_ id: String) -> String {
    if let name = names[id], name != id {
      return names.contains(where: { $0.key != id && $0.value == name }) ? "\(name)（\(id)）" : name
    }
    return id
  }

  private func mode(_ id: String) -> Binding<Mode> {
    Binding {
      switch rules[id] {
      case .inherit: .inherit
      case .system: .system
      case .custom: .custom
      }
    } set: { newMode in
      guard rules.entries[id] != nil else { return }
      if case .custom(let value) = rules[id] { drafts[id] = value }
      switch newMode {
      case .inherit: rules[id] = .inherit
      case .system: rules[id] = .system
      case .custom: rules[id] = .custom(drafts[id] ?? global)
      }
      feedback = ""
    }
  }

  @ViewBuilder private func details(_ id: String) -> some View {
    if case .system = rules[id] {
      Label("此应用使用系统滚动，跳过反向、平滑和快捷键。", systemImage: "arrow.uturn.backward")
        .frame(maxWidth: .infinity, maxHeight: .infinity).bed(16)
    } else {
      let independent = mode(id).wrappedValue == .custom
      let profile = Binding<WheelProfile> {
        if case .custom(let value) = rules[id] { return value }
        return global
      } set: { value in
        guard case .custom = rules[id] else { return }
        rules[id] = .custom(value)
      }
      VStack(spacing: 9) {
        HStack {
          axis("纵向", reversed: profile.vertical, smooth: profile.smoothY)
          Spacer()
          axis("横向", reversed: profile.horizontal, smooth: profile.smoothX)
        }.clayRow()
        HStack(spacing: 12) {
          Text("平滑手感")
          ClaySegments(values: WheelFeel.allCases, selection: profile.feel) { $0.rawValue }
          WheelTuningMenu(tuning: profile.tuning, feel: profile.feel)
        }
        Text(independent ? "仅对这个应用生效。" : "优先使用鼠标自己的设置，否则跟随全局。")
          .font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
      }.disabled(!independent)
    }
  }

  private func axis(_ title: String, reversed: Binding<Bool>, smooth: Binding<Bool>) -> some View {
    HStack(spacing: 10) {
      Text(title).bold()
      Toggle("反向", isOn: reversed).accessibilityLabel(title + "反向")
      Toggle("平滑", isOn: smooth).accessibilityLabel(title + "平滑")
    }.toggleStyle(ClaySwitch())
  }

  private var runningMenu: some View {
    Menu("从运行中的应用添加") {
      ForEach(
        NSWorkspace.shared.runningApplications.filter {
          $0.activationPolicy == .regular && !$0.isTerminated && $0.bundleIdentifier != nil
        }.sorted {
          ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "")
            == .orderedAscending
        }, id: \.processIdentifier
      ) { app in
        if let id = app.bundleIdentifier {
          Button(app.localizedName ?? id) { insert(id.lowercased(), name: app.localizedName) }
        }
      }
    }.clayMenu().fixedSize()
  }

  private func choose() {
    guard let window = anchor.window, window.attachedSheet == nil, picker == nil else { return }
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.applicationBundle]
    panel.treatsFilePackagesAsDirectories = false
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.allowsMultipleSelection = true
    panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
    panel.prompt = "添加"
    picker = panel
    panel.beginSheetModal(for: window) { [weak panel] response in
      guard let panel, picker === panel else { return }
      picker = nil
      if response == .OK { _ = add(panel.urls) }
    }
  }

  private func insert(_ id: String, name: String?) {
    let existing = rules.entries[id] != nil
    if !existing { rules[id] = .inherit }
    guard rules.entries[id] != nil else {
      feedback = "未能添加，请检查应用标识"
      return
    }
    if let name, !name.isEmpty { names[id] = name }
    selected = id
    feedback = existing ? "已选中已有规则，原设置已保留" : "已添加，当前沿用设备或全局设置"
  }

  static func applicationID(at url: URL) -> String? {
    guard url.isFileURL, url.pathExtension.lowercased() == "app" else { return nil }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    guard let bundle = Bundle(url: url),
      bundle.infoDictionary?["CFBundlePackageType"] as? String == "APPL",
      let id = bundle.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
      !id.isEmpty else { return nil }
    return id
  }

  private func add(_ urls: [URL]) -> Bool {
    var accepted = 0
    for url in urls {
      guard let id = Self.applicationID(at: url) else { continue }
      insert(id, name: url.deletingPathExtension().lastPathComponent)
      if rules.entries[id] != nil { accepted += 1 }
    }
    if accepted == 0 {
      feedback = "请选择可读取且包含应用标识的 .app"
    } else if urls.count > 1 {
      feedback = "已识别 \(accepted) 个应用，跳过 \(urls.count - accepted) 项。已有规则保持不变。"
    }
    return accepted > 0
  }
}
