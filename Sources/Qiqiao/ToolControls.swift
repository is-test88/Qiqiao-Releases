import SwiftUI

@MainActor final class ToolControls: NSObject, NSWindowDelegate {
  private var panel: Popup?
  private var module: Module?
  private weak var wheel: Wheel?

  func close() {
    wheel?.trial.cancel()
    wheel = nil
    module = nil
    panel?.delegate = nil
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
  }

  func windowDidResignKey(_ notification: Notification) {
    guard let window = notification.object as? NSWindow, window === panel else { return }
    wheel?.trial.cancel()
  }

  func toggle(_ item: Module, model: Model, manage: @escaping () -> Void) {
    let wasVisible = module == item
    close()
    guard !wasVisible, let frame = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
      ?? NSScreen.main)?.visibleFrame else { return }
    let size = QuickControls.size(item)
    let window = Popup(contentRect: CGRect(origin: .zero, size: size),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    window.setFrameOrigin(CGPoint(x: min(frame.maxX - size.width - 8,
      max(frame.minX + 8, NSEvent.mouseLocation.x - size.width / 2)), y: frame.maxY - size.height - 10))
    window.isOpaque = false
    window.backgroundColor = .clear
    window.isMovableByWindowBackground = true
    window.hidesOnDeactivate = false
    window.level = .floating
    window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
    window.dismissAction = { [weak self] in self?.close() }
    window.delegate = self
    module = item
    if item == .mouse { wheel = model.wheel }
    window.contentView = NSHostingView(rootView: QuickControls(model: model, item: item,
      manage: { [weak self] in self?.close(); manage() }, close: { [weak self] in self?.close() })
      .frame(width: size.width, height: size.height))
    panel = window
    window.makeKeyAndOrderFront(nil)
  }
}

struct QuickControls: View {
  static func size(_ item: Module) -> CGSize {
    CGSize(width: 432, height: item == .mouse ? 398 : 308)
  }

  let model: Model
  let item: Module
  let manage: () -> Void
  let close: () -> Void
  @State private var extras = false
  @State private var message = ""
  @State private var minutes = "45"
  @State private var until = Date.now.addingTimeInterval(3600)
  @State private var byTime = false

  var body: some View { panelContent.panelHintLayer() }

  @ViewBuilder private var panelContent: some View {
    VStack(spacing: 12) {
      HStack {
        Image(systemName: item == .mouse ? "computermouse" : "sun.max")
          .foregroundStyle(Color.studioAccent)
        Text(item.rawValue).font(.headline)
        Spacer()
        PanelIcon(title: "打开" + item.rawValue + "设置", symbol: "gearshape", action: manage)
        PanelIcon(title: "关闭 Esc", symbol: "xmark", action: close).keyboardShortcut(.cancelAction)
      }
      if item == .awake { wake } else {
        mouse
        HStack {
          @Bindable var wheel = model.wheel
          Menu {
            Section("仅本次使用") {
              Toggle("模拟触控板滚动（试验）", isOn: $wheel.phaseTrial)
              Toggle("保留高精度滚轮的细微移动", isOn: $wheel.precisionWheel)
            }
          } label: {
            Label("滚动兼容性", systemImage: "slider.horizontal.3")
          }.clayMenu().fixedSize()
          Spacer()
          #if !QIQIAO_STORE
          Button("设备与脚本…") { extras = true }
            .sheet(isPresented: $extras) { MouseExtras(buttons: model.wheel.buttons) }
          #endif
        }
      }
    }.buttonStyle(PanelAction()).padding(16).tint(Color.studioAccent)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .foregroundStyle(.primary).studioGlass(18)
  }

  @ViewBuilder private func wakeStatus(at now: Date, session: UUID) -> some View {
    let power = model.power
    VStack(spacing: 10) {
      HStack {
        if power.active {
          Text(
            power.end.map { "剩余 " + Power.format(max(0, Int(ceil($0.timeIntervalSince(now))))) }
              ?? "持续唤醒"
          )
              .monospacedDigit()
          if power.end != nil {
            Button("+15 分钟") {
              guard session == power.sessionID else { return }
              message = power.extend(minutes: 15) ? "已延长 15 分钟" : "无法延长，请检查电量和结束时间"
            }.panelHint("在原结束时间上增加 15 分钟 · ⌘=").keyboardShortcut("=", modifiers: .command)
          }
          Button("停止") { if power.sessionID == session { power.stop(); message = "" } }
        } else { Text("选择时长即可开启").foregroundStyle(.secondary) }
        Spacer()
      }
      HStack {
        Toggle("屏幕常亮", isOn: Binding(get: { power.keepDisplay }, set: {
          message = power.setDisplay($0) ? "" : "未能修改屏幕常亮"
        })).toggleStyle(.switch).font(.headline).padding(.leading, 12)
          .panelHint("关闭后电脑继续运行，屏幕可以熄灭")
        Spacer()
      }.frame(height: 60).background(
        WakeHorizon(
          active: power.active, lit: power.keepDisplay,
          remaining: power.end?.timeIntervalSince(now), length: power.sessionLength)
      )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
  }

  private var wake: some View {
    let power = model.power
    let session = power.sessionID
    return VStack(spacing: 10) {
      if power.end != nil {
        TimelineView(.periodic(from: .now, by: 1)) { clock in
          wakeStatus(at: clock.date, session: session)
        }
      } else {
        wakeStatus(at: .now, session: session)
      }
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
        ForEach(WakeMenuTimes.options, id: \.self) { n in
          Button {
            guard session == power.sessionID else { return }
            model.startPower(n, display: power.keepDisplay)
            message = model.note
          } label: {
            Text(WakeMenuTimes.label(n))
              .foregroundStyle(power.selectedMinutes == n ? Color.white : Color.primary)
              .font(.system(size: 13, weight: .medium)).monospacedDigit()
              .frame(maxWidth: .infinity).frame(height: 34)
              .background(power.selectedMinutes == n ? Color.studioAccent : Color.studioPanel,
                in: RoundedRectangle(cornerRadius: 9))
              .contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityLabel(WakeMenuTimes.label(n))
            .panelHint((power.active ? "重新计时 · " : "保持唤醒 · ") + WakeMenuTimes.label(n)).accessibilityAddTraits(power.selectedMinutes == n ? .isSelected : [])
        }
      }
      HStack {
        Picker("自定", selection: $byTime) {
          Text("自定时长").tag(false)
          Text("到指定时间").tag(true)
        }.labelsHidden().fixedSize()
        if byTime {
          DatePicker("结束", selection: $until, displayedComponents: [.date, .hourAndMinute])
            .labelsHidden().fixedSize()
        } else {
          TextField("1–1440", text: $minutes).textFieldStyle(.roundedBorder).frame(width: 76)
          Text("分钟")
        }
        Spacer()
        Button(power.active ? "更新" : "开始") {
          guard session == power.sessionID else { return }
          if byTime {
            let end = Calendar.current.dateInterval(of: .minute, for: until)?.start ?? until
            message = power.startUntil(end, display: power.keepDisplay) ? "已更新结束时间" : "请选择未来 25 小时内的时刻，并检查电量"
          } else if let n = Int(minutes), (1...1440).contains(n) {
            model.startPower(n, display: power.keepDisplay)
            message = model.note
          } else { message = "请输入 1–1440 的整数" }
        }.buttonStyle(PanelAction(primary: true))
      }
      let status = message.isEmpty ? (power.active ? power.sessionSummary : (power.idleReason ?? "")) : message
      if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(status) }
    }
    .onChange(of: power.sessionID) { message = "" }
  }

  private var mouse: some View {
    @Bindable var wheel = model.wheel
    return VStack(spacing: 10) {
      HStack {
        Image(systemName: "arrow.up.and.down").foregroundStyle(Color.studioDetail)
        Toggle("纵向反向", isOn: $wheel.vertical).panelHint((wheel.vertical ? "关闭" : "开启") + "纵向反向滚动")
        Toggle("纵向平滑", isOn: $wheel.smoothY).panelHint((wheel.smoothY ? "关闭" : "开启") + "纵向平滑滚动")
        Spacer()
        WheelTuningMenu(tuning: $wheel.tuning, feel: $wheel.feel, restoreAutomatic: wheel.matchNotches ? nil : { wheel.matchNotches = true })
      }
      HStack {
        Image(systemName: "arrow.left.and.right").foregroundStyle(Color.studioDetail)
        Toggle("横向反向", isOn: $wheel.horizontal).panelHint((wheel.horizontal ? "关闭" : "开启") + "横向反向滚动")
        Toggle("横向平滑", isOn: $wheel.smoothX).panelHint((wheel.smoothX ? "关闭" : "开启") + "横向平滑滚动")
        Spacer()
        Button(wheel.buttons.enabled ? "恢复系统按键" : "启用按键映射") {
          if wheel.buttons.enabled { wheel.buttons.stop() } else { wheel.buttons.start() }
          message = wheel.buttons.message
        }.disabled(wheel.buttons.damaged || wheel.trial.remaining > 0)
      }
      HStack {
        Picker("手感", selection: $wheel.feel) {
          ForEach(WheelFeel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.segmented)
          .disabled(!wheel.smoothX && !wheel.smoothY)
        if wheel.savedPreset != nil && wheel.changedPreset {
          Button("还原") {
            guard wheel.trial.remaining == 0, !wheel.damagedPreset else { return }
            wheel.restorePreferences()
            message = wheel.presetMessage
          }.panelHint("恢复上次保存的设置，并停止增强").disabled(wheel.trial.remaining > 0 || wheel.damagedPreset)
        }
        if wheel.changedPreset && !wheel.damagedPreset && wheel.trial.remaining == 0 {
          Button("重试保存") {
            wheel.savePreferences()
            message = wheel.presetMessage
          }
        }
      }
      WheelSampleTape(width: 398, height: 108)
      HStack {
        if !wheel.enabled && !wheel.waitingForMouseTool {
          Button("开启滚轮增强") {
            message = wheel.start(trialOnly: false)
            if wheel.enabled { message = "" }
          }.buttonStyle(PanelAction(primary: true))
        }
        if wheel.trial.remaining > 0 {
          Button("继续使用 · \(wheel.trial.remaining) 秒") { wheel.keepTrial(); message = "" }.monospacedDigit().buttonStyle(PanelAction(primary: true))
        }
        Button(wheel.waitingForMouseTool ? "取消自动恢复" : wheel.enabled ? "恢复系统滚动" : "试滚 10 秒") {
          if wheel.enabled || wheel.waitingForMouseTool { wheel.disableEnhancement(); message = "" }
          else { message = wheel.start(); if wheel.enabled { message = "" } }
        }.buttonStyle(PanelAction(primary: false))
          .panelHint(wheel.waitingForMouseTool ? "取消自动恢复滚轮增强" :
            wheel.enabled ? "关闭滚轮增强，恢复系统滚动" : "试滚 10 秒，到期自动恢复")
      }
      let state = wheel.waitingForMouseTool ? "其他鼠标增强工具退出后自动恢复" : wheel.trial.remaining > 0 ? "临时试滚 · 到期自动停止" : wheel.enabled ? "滚轮增强已开启" : "当前使用系统滚动"
      let warning = wheel.damagedPreset ? " · 无法读取设置" : wheel.changedPreset ? " · 设置未保存" : ""
      Text(state + warning).font(.callout.bold())
      let feedback = wheel.enabled ? wheel.lastFeedback.map { "上次滚轮 · " + $0.message } : nil
      let status = message.isEmpty ? (wheel.recovery ?? feedback ?? "") : message
      if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(status) }
    }.toggleStyle(.switch).controlSize(.small).disabled(wheel.showingEditor)
  }
}
