#if !QIQIAO_STORE
  import SwiftUI

  enum LogiEntryState: Equatable {
    case checking, missing, unknown, permission, unavailable
    case recognized(String)

    static func resolve(_ devices: [LogiDevice], permission: Bool) -> Self {
      if let device = devices.first(where: { $0.recognized }) {
        return .recognized(device.modelName)
      }
      if !permission { return .permission }
      return devices.isEmpty ? .missing : .unknown
    }

    var enabled: Bool {
      if case .recognized = self { return true }
      return false
    }

    var hint: String {
      switch self {
      case .checking: "正在识别罗技鼠标型号…"
      case .missing: "未识别到罗技鼠标，请连接或唤醒鼠标。"
      case .unknown: "暂未识别出鼠标型号，仍可使用通用滚轮和按键设置。"
      case .permission: "请在「系统设置 → 隐私与安全性 → 输入监控」中允许七巧。"
      case .unavailable: "暂时无法读取设备，请重新连接鼠标。"
      case .recognized(let name): "已识别 \(name)，点击设置按键和硬件参数。"
      }
    }
  }

  struct LogiEntryButton: View {
    let state: LogiEntryState
    let trial: Bool
    let action: () -> Void

    var body: some View {
      let allowed = state.enabled && !trial
      let hint = trial && state.enabled ? "请先结束试滚，再设置罗技鼠标。" : state.hint
      Button("我的罗技鼠标", action: action)
        .disabled(!allowed)
        .fixedSize()
        .accessibilityHint(hint)
        .overlay {
          // The disabled control itself cannot reliably receive hover events.
          if !allowed { Color.clear.contentShape(Rectangle()).accessibilityHidden(true) }
        }
        .contentShape(Rectangle())
        .panelHint(hint)
    }
  }

  struct LogiMouseEntry: View {
    let wheel: Wheel
    @Environment(\.appearsActive) private var active
    @State private var open = false
    @State private var hovering = false
    @State private var identities: [LogiDevice] = []
    @State private var state = LogiEntryState.checking
    @State private var controller = MyMouseController()

    var body: some View {
      let trial = wheel.trial.remaining > 0
      let allowed = state.enabled && !trial
      LogiEntryButton(state: state, trial: trial) {
        guard allowed else { return }
        controller.prepare(identities)
        open = true
      }
      .onHover { hovering = $0 }
      .task(id: hovering && allowed && !open && active) {
        guard hovering && allowed && !open && active else { return }
        do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
        guard !Task.isCancelled else { return }
        controller.prepare(identities)
        await controller.loadDetails()
      }
      .sheet(isPresented: $open) { MyMouseView(controller: controller, wheel: wheel) }
      // A visible settings window need not appear active. Always resolve the
      // entry once; only poll for connection changes while it appears active.
      .task(id: open ? nil : active) {
        guard !open else { return }
        #if PREVIEW_FIXTURES
          if CommandLine.arguments.contains("--snapshot") {
            state = .missing
            return
          }
        #endif
        let transport = NativeLogiHIDTransport()
        while !Task.isCancelled {
          do {
            let devices = try await transport.identifyMice()
            guard !Task.isCancelled else { return }
            identities = devices
            state = .resolve(devices, permission: transport.checkPermission())
          } catch {
            guard !Task.isCancelled else { return }
            identities = []
            state = transport.checkPermission() ? .unavailable : .permission
          }
          guard active else { return }
          do { try await Task.sleep(for: .seconds(4)) } catch { return }
        }
      }
    }
  }
#endif
