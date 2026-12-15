#if !QIQIAO_STORE
  import SwiftUI
  import CryptoKit

  // User-selected, session-only executables. Never take commands from a document or the pasteboard.
  struct LocalTool: Sendable {
    let url: URL
    let digest: Data
    init(_ file: URL) throws {
      let path = file.resolvingSymlinksInPath()
      let info = try path.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
      guard info.isRegularFile == true, let length = info.fileSize, length <= 128 << 20
      else { throw CocoaError(.fileReadTooLarge) }
      url = path
      digest = Data(SHA256.hash(data: try Data(contentsOf: path, options: .mappedIfSafe)))
    }

    @concurrent func run(_ arguments: [String], module: LocalTool? = nil) async throws -> Bool {
      guard try LocalTool(url).digest == digest else { throw CocoaError(.fileReadCorruptFile) }
      if let module, try LocalTool(module.url).digest != module.digest {
        throw CocoaError(.fileReadCorruptFile)
      }
      try Task.checkCancellation()
      let task = Process()
      task.executableURL = url
      task.arguments = (module.map { [$0.url.path] } ?? []) + arguments
      task.standardInput = FileHandle.nullDevice
      task.standardOutput = FileHandle.nullDevice
      task.standardError = FileHandle.nullDevice
      task.environment = [
        "HOME": NSHomeDirectory(), "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
      ]
      try task.run()
      return await withTaskCancellationHandler {
        for _ in 0..<300 {
          if !task.isRunning { return task.terminationStatus == 0 }
          do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
        }
        if task.isRunning { task.terminate() }
        return false
      } onCancel: {
        if task.isRunning { task.terminate() }
      }
    }
  }

  @MainActor @Observable final class MouseTools {
    var script: (button: Int, file: LocalTool)?
    var logi: LocalTool?
    var node: LocalTool?
    var module: LocalTool?
    var device = ""
    var note = ""
    private var job: Task<Void, Never>?
    var busy: Bool { job != nil }

    func execute(_ tool: LocalTool, arguments: [String] = [], module: LocalTool? = nil) {
      guard !busy else { return }
      note = "正在执行…"
      job = Task {
        defer { job = nil }
        do {
          let ok = try await tool.run(arguments, module: module)
          note = ok ? "工具已退出，请核对实际效果" : "命令未确认完成，请检查设备或脚本"
        } catch { note = "文件已更改或无法执行，请重新选择" }
      }
    }
    func stop() {
      job?.cancel()
      script = nil
    }
  }

  struct MouseExtras: View {
    let buttons: MouseButtons
    @Environment(\.dismiss) private var dismiss
    @State private var number = 3
    @State private var channel = 1
    @State private var setting = "dpi"
    @State private var value = "800"
    @State private var pending: LocalTool?
    @State private var confirm = false
    private let choices = [
      "dpi": ["400", "800", "1200", "1600", "2400", "3200"],
      "speed": ["0.25", "0.5", "0.75", "1.0"], "smartshift": ["on", "free", "off"],
      "smartshift-sensitivity": ["20", "50", "80"], "scroll-speed": ["0.2", "0.5", "0.8"],
    ]

    private func choose(_ handler: (LocalTool) -> Void) {
      let panel = NSOpenPanel()
      guard panel.runModal() == .OK, let url = panel.url else { return }
      do { handler(try LocalTool(url)) } catch { buttons.tools.note = "请选择可读取的本地文件" }
    }

    var body: some View {
      @Bindable var tools = buttons.tools
      let valid = tools.device.wholeMatch(of: /dev[0-9a-fA-F]{8}/) != nil
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text("Logi 设备").font(.headline)
          Spacer()
          Button("完成") { dismiss() }
        }
        Text("需自行安装 Logi Options+ 和对应工具。设备设置可能长期保留。").font(.caption)
        TextField("设备 ID，如 dev00000020", text: $tools.device)
        HStack {
          Button(tools.logi?.url.lastPathComponent ?? "选择 logi…") { choose { tools.logi = $0 } }
          Picker("", selection: $setting) {
            Text("DPI").tag("dpi")
            Text("指针速度").tag("speed")
            Text("SmartShift").tag("smartshift")
            Text("切换阈值").tag("smartshift-sensitivity")
            Text("滚轮速度").tag("scroll-speed")
          }.onChange(of: setting) { value = choices[setting]![0] }
          Picker("", selection: $value) { ForEach(choices[setting]!, id: \.self) { Text($0) } }
          Button("应用…") { confirm = true }.disabled(!valid || tools.logi == nil || tools.busy)
        }.labelsHidden()
          .alert("应用到 " + tools.device + "？", isPresented: $confirm) {
            Button("应用") {
              if let file = tools.logi, valid, choices[setting]?.contains(value) == true {
                tools.execute(file, arguments: ["-d", tools.device, "set", setting, value])
              }
            }
            Button("取消", role: .cancel) {}
          } message: {
            Text((tools.logi?.url.path ?? "") + "\n" + setting + " " + value)
          }
        Divider()
        Text("Easy-Switch · 选择 Node 和 logi-easy-switch 的 src/cli.mjs")
        HStack {
          Button(tools.node?.url.lastPathComponent ?? "选择 Node…") { choose { tools.node = $0 } }
          Button(tools.module?.url.lastPathComponent ?? "选择 cli.mjs…") {
            choose { tools.module = $0 }
          }
          Picker("通道", selection: $channel) { ForEach(1...3, id: \.self) { Text(String($0)) } }
          SwitchDevice(tools: tools, channel: channel)
            .disabled(!valid || tools.node == nil || tools.module == nil || tools.busy)
        }
        Divider()
        Text("按键脚本 · 只在本次按键映射生效，停止映射后移除").font(.headline)
        HStack {
          Stepper(number == 2 ? "中键" : "侧键 \(number)", value: $number, in: 2...31)
          Button("选取可执行脚本…") { choose { pending = $0 } }.disabled(tools.busy)
          if let script = tools.script {
            Button("移除 \(script.button) · " + script.file.url.lastPathComponent) {
              tools.script = nil
            }
          }
        }.alert(
          "允许按键 \(number) 运行此脚本？",
          isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
          )
        ) {
          Button("绑定") {
            if let pending {
              tools.script = (number, pending)
              tools.note = "请启用按键映射。已有按键规则优先。"
            }
          }
          Button("取消", role: .cancel) {}
        } message: {
          Text((pending?.url.path ?? "") + "\n每次触发均以当前用户权限运行，不传入参数。请仅绑定可信脚本。")
        }
        Text(tools.note).font(.caption)
      }.padding(20).frame(width: 540)
    }
  }

  private struct SwitchDevice: View {
    let tools: MouseTools
    let channel: Int
    @State private var confirm = false
    var body: some View {
      Button("切换…") { confirm = true }
        .alert("切到通道 \(channel) 后本机可能失去鼠标", isPresented: $confirm) {
          Button("切换 " + tools.device) {
            guard tools.device.wholeMatch(of: /dev[0-9a-fA-F]{8}/) != nil,
              let node = tools.node, let module = tools.module else { return }
            tools.execute(
              node, arguments: ["switch", String(channel), "--device", tools.device, "--yes"],
              module: module)
          }
          Button("取消", role: .cancel) {}
        } message: {
          Text((tools.node?.url.path ?? "") + "\n" + (tools.module?.url.path ?? ""))
        }
    }
  }
#endif
