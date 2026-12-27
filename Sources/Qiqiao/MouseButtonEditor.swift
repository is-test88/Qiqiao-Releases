import SwiftUI
import UniformTypeIdentifiers

struct MouseButtonEditor: View {
  @Bindable var buttons: MouseButtons
  let onClose: () -> Void

  private enum Input { case mouse, keyboard }
  @State private var app: String?
  @State private var number = 2
  @State private var recording: Input?
  @State private var monitor: Any?
  @State private var anchor = NSView()
  @State private var notice = ""
  @State private var picker: NSOpenPanel?
  @State private var confirming = false
  #if !QIQIAO_STORE
    @State private var pendingScript: LocalTool?
  #endif

  private struct Owner: NSViewRepresentable {
    let anchor: NSView
    func makeNSView(context: Context) -> NSView { anchor }
    func updateNSView(_ view: NSView, context: Context) {}
  }

  private var busy: Bool { picker != nil || buttons.choosing }
  private var binding: MouseBinding? { buttons.rules.binding(number, app: app) }
  private var mapped: [Int] { buttons.rules.buttons(app: app) }

  var body: some View {
    VStack(spacing: 12) {
      HStack {
        Label("鼠标按键", systemImage: "computermouse").font(.headline)
          .accessibilityAddTraits(.isHeader)
        Text("共 \(buttons.rules.count) 条规则").font(.caption)
        Spacer()
        if !buttons.damaged {
          Toggle(
            "启用映射",
            isOn: Binding(
              get: { buttons.enabled },
              set: { enabled in
                notice = ""
                if enabled { buttons.start() } else { buttons.stop() }
              })
          ).toggleStyle(ClaySwitch()).disabled(busy)
        }
        Button(buttons.choosing ? "退出编辑" : "完成", action: onClose).keyboardShortcut(.cancelAction).buttonStyle(
          ClayButton(primary: true))
      }.disabled(recording != nil)
      if buttons.damaged {
        damaged.disabled(busy)
      } else {
        VStack(spacing: 12) {
          scope
          trigger
          action
        }.disabled(recording != nil || busy)
        feedback
      }
    }
    .font(.system(size: 13)).foregroundStyle(Color.ink).buttonStyle(ClayButton())
    .padding(20).frame(width: 600, height: 420)
    .background {
      RoundedRectangle(cornerRadius: 24, style: .continuous)
        .fill(Color.studioPanel)
        .overlay(
          RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(Color.studioLine, lineWidth: 0.5)
        )
        .background(Owner(anchor: anchor).frame(width: 0, height: 0))
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) {
      note in
      if let window = note.object as? NSWindow, window === anchor.window { finish() }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification))
    { _ in
      cancelPicker()
    }
    .onExitCommand {
      if picker != nil { cancelPicker() } else if recording != nil { finish() } else { onClose() }
    }
    .onChange(of: buttons.damaged) { _, _ in
      cancelPicker()
      finish()
    }
    .onDisappear {
      cancelPicker()
      finish()
    }
  }

  private var damaged: some View {
    VStack(spacing: 14) {
      Label("按键规则无法读取，已暂停映射", systemImage: "exclamationmark.triangle").font(.headline)
      Text("原设置仍保留。清除后可重新设置所有应用的鼠标按键。")
      Button("清除按键规则…") { confirming = true }
        .alert("清除所有鼠标按键规则？", isPresented: $confirming) {
          Button("取消", role: .cancel) {}
          Button("清除规则", role: .destructive) {
            app = nil
            number = 2
            buttons.reset()
          }
        } message: {
          Text("全局和各应用的按键规则都会被删除，无法撤销。滚轮设置不变。")
        }
      Text(buttons.message).font(.caption).lineLimit(2)
    }.frame(maxWidth: .infinity, maxHeight: .infinity).bed(16)
  }

  private var running: [NSRunningApplication] {
    NSWorkspace.shared.runningApplications.filter {
      $0.activationPolicy == .regular && !$0.isTerminated && $0.bundleIdentifier != nil
        && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
    }.sorted {
      ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending
    }
  }

  private var scope: some View {
    HStack(spacing: 12) {
      Label("生效范围", systemImage: "macwindow")
      Menu {
        Button("全局") { select(nil) }
        if !buttons.rules.apps.isEmpty {
          Divider()
          Text("已设置的应用")
          ForEach(buttons.rules.apps, id: \.self) { id in
            Button(id) { select(id) }
          }
        }
        Divider()
        Menu("运行中的应用") {
          let apps = running
          if apps.isEmpty { Text("暂无其他应用") }
          ForEach(apps, id: \.processIdentifier) { item in
            if let id = item.bundleIdentifier {
              Button(item.localizedName.map { $0 + "（" + id + "）" } ?? id) { select(id.lowercased()) }
            }
          }
        }
      } label: {
        Text(app ?? "全局").lineLimit(1).truncationMode(.middle)
      }.clayMenu().accessibilityLabel("生效范围").accessibilityValue(app ?? "全局")
        .panelHint(app ?? "应用未单独设置的按键会继承全局规则")
      Text("按前台应用生效").font(.caption).fixedSize()
    }.padding(.vertical, 5).clayRow()
  }

  private func select(_ id: String?) {
    app = id
    number = buttons.rules.buttons(app: id).first ?? number
    notice = ""
  }

  private func name(_ n: Int) -> String { n == 2 ? "中键" : n == 3 ? "侧键 1（常用后退）" : n == 4 ? "侧键 2（常用前进）" : "按钮 \(n)" }

  private var trigger: some View {
    HStack(spacing: 12) {
      Label("鼠标按键", systemImage: "computermouse")
      Menu {
        ForEach(2...4, id: \.self) { n in
          Button(name(n) + (n == 2 ? "" : "（按钮 \(n)）") + (mapped.contains(n) ? "（已设置）" : "")) {
            number = n
            notice = ""
          }
        }
        Menu("更多按键（5–31）") {
          ForEach(5...31, id: \.self) { n in
            Button(name(n) + (mapped.contains(n) ? "（已设置）" : "")) {
              number = n
              notice = ""
            }
          }
        }
      } label: {
        Text(name(number)).frame(minWidth: 55)
      }
      .clayMenu().fixedSize().accessibilityLabel("手动选择鼠标按键").panelHint("手动选择鼠标按键").accessibilityValue(name(number))
      Button("录制按键…") { begin(.mouse) }.buttonStyle(ClayButton(primary: true)).accessibilityHint("在本窗口按一次中键或侧键，按 Esc 取消")
      Spacer()
      Menu("已设置 \(mapped.count) 个按键") {
        ForEach(mapped, id: \.self) { n in
          let title = name(n) + "　" + describe(buttons.rules.binding(n, app: app))
          Button(
            title.count > 36 ? String(title.prefix(23)) + "…" + String(title.suffix(11)) : title
          ) {
            number = n
            notice = ""
          }.accessibilityLabel(title)
        }
      }.clayMenu().fixedSize().disabled(mapped.isEmpty)
        .accessibilityLabel("查看此范围已设置的按键").panelHint("查看此范围已设置的按键")
    }.padding(.vertical, 5).clayRow()
  }

  private func describe(_ value: MouseBinding?) -> String {
    switch value {
    case .shortcut(let key): key.label
    case .open(let target): "打开" + kindName(target.kind) + " " + target.name
    case .system, nil: "系统原样"
    }
  }

  private var action: some View {
    let inherited = app != nil && binding == nil
    let value = inherited ? buttons.rules.binding(number, app: nil) : binding
    let title = name(number) + "  →  " + describe(value)
    return VStack(spacing: 12) {
      HStack {
        Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
          .panelHint(title).accessibilityLabel(title)
        if inherited { Text("继承全局").font(.caption).fixedSize() }
        Spacer()
        Button(app == nil ? "删除映射" : "继承全局") { save(nil) }
          .fixedSize().disabled(binding == nil)
          .panelHint(app == nil ? "移除此按键的全局规则" : "删除此应用的当前按键规则，重新跟随全局设置")
      }
      HStack(spacing: 10) {
        Button("系统原样") { save(.system) }
          .panelHint("让系统或应用处理此按键，忽略全局快捷键")
        Menu("预设快捷键") {
          ForEach(MouseShortcut.presets.indices, id: \.self) { i in
            let item = MouseShortcut.presets[i]
            Button(item.title + "（" + item.shortcut.label + "）") { save(.shortcut(item.shortcut)) }
          }
        }.clayMenu().fixedSize()
        Button("录制自定义快捷键…") { begin(.keyboard) }
          .accessibilityHint("在本窗口按下快捷键即可保存，按 Esc 取消")
        Menu("打开…") {
          Button("应用…") { choose(.application) }
          Button("文档…") { choose(.document) }
          Button("文件夹…") { choose(.folder) }
        }.clayMenu().fixedSize().accessibilityLabel("选择要打开的应用、文档或文件夹").panelHint("选择要打开的应用、文档或文件夹")
          .accessibilityHint("选择后保存为当前范围内此按键的操作")
      }
      Text("更改自动保存在本机。编辑时暂停映射，重启七巧、休眠或切换用户后需重新启用。")
        .font(.caption)
      #if !QIQIAO_STORE
        Divider()
        HStack(spacing: 10) {
          Text("运行本机脚本").font(.callout.weight(.medium))
          Spacer()
          if let script = buttons.tools.script {
            Text("\(name(script.button)) → \(script.file.url.lastPathComponent)")
              .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Button("移除脚本") { buttons.tools.script = nil }
          }
          Button("绑定当前按键脚本…") { chooseScript() }
            .disabled(buttons.tools.busy)
            .panelHint("仅在本次按键映射生效，执行前校验文件摘要，不传入剪贴板内容")
        }
        .alert(
          "允许\(name(number))运行此脚本？",
          isPresented: Binding(
            get: { pendingScript != nil },
            set: { if !$0 { pendingScript = nil } }
          )
        ) {
          Button("绑定") {
            if let tool = pendingScript {
              buttons.tools.script = (number, tool)
              notice = "已为\(name(number))绑定本机脚本（已有按键规则优先，停止映射后移除）"
            }
            pendingScript = nil
          }
          Button("取消", role: .cancel) { pendingScript = nil }
        } message: {
          Text((pendingScript?.url.path ?? "") + "\n每次触发均以当前用户权限运行，不传入参数。请仅绑定可信脚本。")
        }
      #endif
    }.padding(14).frame(maxWidth: .infinity, maxHeight: .infinity).bed(16)
  }

  private func kindName(_ kind: MouseOpenTarget.Kind) -> String {
    switch kind {
    case .application: "应用"
    case .document: "文档"
    case .folder: "文件夹"
    }
  }

  private func cancelPicker() {
    let current = picker
    picker = nil
    current?.cancel(nil)
  }

  private func choose(_ kind: MouseOpenTarget.Kind) {
    guard buttons.editing, !buttons.damaged, !busy, recording == nil,
      let window = anchor.window, window.isKeyWindow, window.attachedSheet == nil
    else { return }
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = false
    panel.resolvesAliases = false
    panel.canCreateDirectories = false
    panel.treatsFilePackagesAsDirectories = false
    panel.canChooseDirectories = kind == .folder
    panel.canChooseFiles = kind != .folder
    switch kind {
    case .application:
      panel.allowedContentTypes = [.applicationBundle]
      panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
    case .document: panel.allowedContentTypes = [.data]
    case .folder: panel.allowedContentTypes = [.folder]
    }
    let scope = app
    let key = number
    let original = buttons.rules
    panel.message = "为\(scope ?? "全局")的\(name(key))选择要打开的\(kindName(kind))"
    panel.prompt = "选择并保存"
    notice = ""
    picker = panel
    panel.beginSheetModal(for: window) { [weak panel, weak window] response in
      guard let panel, picker === panel else { return }
      picker = nil
      guard response == .OK, let url = panel.url, let window,
        anchor.window === window, window.isVisible, NSApp.isActive,
        buttons.editing, !buttons.damaged, !buttons.choosing,
        number == key, app == scope, buttons.rules == original
      else { return }
      buttons.choose(url, kind: kind, button: key, app: scope)
    }
  }

  private func save(_ value: MouseBinding?) {
    notice = ""
    buttons.set(value, button: number, app: app)
  }

  #if !QIQIAO_STORE
    private func chooseScript() {
      let panel = NSOpenPanel()
      panel.allowsMultipleSelection = false
      panel.canChooseDirectories = false
      panel.canChooseFiles = true
      guard panel.runModal() == .OK, let url = panel.url else { return }
      do {
        pendingScript = try LocalTool(url)
      } catch {
        notice = "请选择可读取的本地可执行脚本"
      }
    }
  #endif

  private var feedback: some View {
    HStack {
      if buttons.choosing {
        ProgressView().controlSize(.small).accessibilityHidden(true)
      }
      let text =
        buttons.choosing ? "正在保存打开位置，请稍候。" : (notice.isEmpty ? buttons.message : notice)
      Text(text.isEmpty ? "先选按键，再选择快捷键或要打开的项目。左键和右键保持原样。" : text)
        .lineLimit(2).help(text).frame(maxWidth: .infinity, alignment: .leading)
      if recording != nil { Button("取消录制") { finish() } }
    }.font(.system(size: 12)).frame(height: 36)
      .onChange(of: notice) { _, value in
        if !value.isEmpty { AccessibilityNotification.Announcement(value).post() }
      }
  }

  private func finish() {
    guard recording != nil else { return }
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    recording = nil
    notice = ""
  }

  private func begin(_ input: Input) {
    guard let window = anchor.window, window.isKeyWindow, recording == nil else { return }
    recording = input
    notice =
      input == .mouse
      ? "请在本窗口按一次中键或侧键，仅选中按键。Esc 取消。"
      : "请按下含 ⌘、⌥ 或 ⌃ 的快捷键，录入即保存。Esc 取消。"
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .otherMouseDown]) {
      [weak window] event in
      let handled = MainActor.assumeIsolated {
        guard let window, window.isKeyWindow, anchor.window === window, event.window === window
        else {
          finish()
          return false
        }
        if event.type == .keyDown && event.keyCode == 53 {
          finish()
          return true
        }
        switch input {
        case .mouse:
          guard event.type == .otherMouseDown, (2...31).contains(event.buttonNumber) else {
            return true
          }
          number = event.buttonNumber
          finish()
          notice = "已选中" + name(number) + "，请选择要执行的操作。"
        case .keyboard:
          guard event.type == .keyDown, !event.isARepeat else { return true }
          guard let key = MouseShortcut.capture(event) else {
            notice = "请换用含 ⌘、⌥ 或 ⌃ 的组合，不能使用 ⌘Q。Esc 取消。"
            return true
          }
          finish()
          save(.shortcut(key))
        }
        return true
      }
      return handled ? nil : event
    }
    if monitor == nil {
      finish()
      notice = "未能开始录制，请重试。"
    }
  }
}
