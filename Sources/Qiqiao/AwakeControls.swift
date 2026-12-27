import SwiftUI
import UserNotifications

struct AwakeControls: View {
  @Environment(\.featureVisit) private var visit
  let model: Model
  @State private var time = AwakeTimePicker()
  @State private var custom = false
  private enum Timing: String, CaseIterable {
    case minutes = "按分钟"
    case deadline = "到指定时间"
  }
  @State private var timing = Timing.minutes
  @State private var minutes = "45"
  @State private var hovering: Int?
  @FocusState private var focusedDuration: Int?
  #if PREVIEW_FIXTURES
    @State private var options =
      CommandLine.arguments.contains("--snapshot")
      && CommandLine.arguments.contains("--awake-launch")
  #else
    @State private var options = false
  #endif
  var body: some View {
    if options {
      LaunchControls(settings: model.launch) { options = false }
    } else {
      controls
        .onAppear { model.power.refreshBattery() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
          model.power.refreshBattery()
        }
        #if PREVIEW_FIXTURES
          .onAppear {
            if CommandLine.arguments.contains("--snapshot")
              && CommandLine.arguments.contains("--awake-custom")
            {
              if let index = CommandLine.arguments.firstIndex(of: "--awake-minutes"),
                CommandLine.arguments.indices.contains(index + 1)
              {
                timing = .minutes
                minutes = CommandLine.arguments[index + 1]
              } else {
                timing = .deadline
                time.pick(hour: 23)
                time.pick(minute: 59)
              }
              custom = true
            }
          }
        #endif
    }
  }
  @ViewBuilder private var controls: some View {
    WorkspacePage {
      VStack(spacing: 0) {
        sessionHeader
          .overlay(alignment: .topTrailing) {
            if let duration = proposedDuration {
              TimelineView(.everyMinute) { clock in
                Text(WakePreview.label(minutes: duration, active: model.power.active, now: clock.date))
                  .font(WorkspaceType.row).foregroundStyle(Color.studioDetail)
                  .padding(16)
              }.allowsHitTesting(false).accessibilityHidden(true)
            }
          }
        Divider()
        durationControls.padding(.horizontal, 16).padding(.vertical, 14)
      }.clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).workspaceSurface().featureTarget(visit?.target == .battery && !showBatteryRules && !model.power.autoAC ? .battery : .session)
      if showBatteryRules || model.power.autoAC {
        WorkspaceGroup("电源规则", target: .battery) {
          powerControls
        }
      }
      WorkspaceGroup("启动与通知", target: .launch) {
        LaunchControls(settings: model.launch, back: nil)
      }
    }
  }

  @ViewBuilder private var sessionHeader: some View {
    let power = model.power
    if power.end != nil {
      TimelineView(.periodic(from: .now, by: 1)) { clock in
        sessionFace(at: clock.date)
      }
    } else {
      sessionFace(at: .now)
    }
  }

  private func sessionFace(at now: Date) -> some View {
    let power = model.power
    let lit = power.active ? power.display : power.keepDisplay
    let session = power.sessionID
    return VStack(alignment: .leading, spacing: 12) {
      if power.active {
        HStack(spacing: 8) {
          Text(lit ? "屏幕常亮中" : "电脑唤醒中").font(.headline)
          if power.end != nil {
            Button("+15 分钟") {
              guard session == power.sessionID else { return }
              model.say(power.extend(minutes: 15) ? "已延长 15 分钟" : "无法延长，请检查电量和结束时间")
            }.keyboardShortcut("=", modifiers: .command).buttonStyle(.bordered)
          }
          Button("停止唤醒") { if session == power.sessionID { power.stop() } }
            .help("停止七巧的计时。其他应用仍可能让电脑保持唤醒。")
            .buttonStyle(.bordered)
        }
      }
      if let end = power.end {
        Text(Power.format(max(0, Int(ceil(end.timeIntervalSince(now))))))
            .font(.system(size: 32, weight: .medium, design: .rounded)).monospacedDigit()
            .accessibilityLabel("剩余时间")
          .accessibilityValue(Power.format(max(0, Int(ceil(end.timeIntervalSince(now))))))
        Text(power.sessionSummary).foregroundStyle(.secondary)
      } else if power.active {
        Text("持续唤醒").font(.title.bold())
        Text(power.sourceAC || power.unplug ? power.sessionSummary : "手动开启，退出七巧时结束")
          .foregroundStyle(.secondary)
      } else {
        Text(power.idleReason ?? "选择唤醒时长").font(.title2.weight(.medium))
      }
      Picker("唤醒方式", selection: Binding(get: { lit }, set: { value in
        guard session == power.sessionID else { return }
        if !power.setDisplay(value) { model.say("未能切换，保留原有设置") }
      })) {
        Text("允许屏幕休眠").tag(false)
        Text("保持屏幕常亮").tag(true)
      }.pickerStyle(.segmented).labelsHidden().frame(width: 278)
        .panelHint("两种方式都保持电脑运行，切换不改变结束时间")
    }.padding(.horizontal, 16).padding(.vertical, 14)
      .frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
      .help(power.active ? sessionDetails : "退出七巧时结束唤醒")
  }

  private var sessionDetails: String {
    let power = model.power
    return power.sessionSummary + "，" + (power.display ? "屏幕常亮" : "允许屏幕休眠")
  }

  private var showBatteryRules: Bool {
    #if PREVIEW_FIXTURES
      let args = CommandLine.arguments
      if args.contains("--snapshot"), let index = args.firstIndex(of: "--battery-fixture"),
        args.indices.contains(index + 1)
      {
        return args[index + 1] == "available"
      }
    #endif
    return model.power.batteryAvailable
  }

  private var powerControls: some View {
    @Bindable var power = model.power
    return HStack(spacing: 18) {

      if showBatteryRules {
        StudioToggleRow("接电时唤醒", isOn: $power.autoAC).panelHint("接电自动开启，拔电后结束自动唤醒")
        StudioToggleRow("拔电时停止", isOn: $power.unplug)
          .panelHint("开启后，手动和启动时的唤醒也会在拔电时结束")
        StudioToggleRow("低于 20% 停止", isOn: $power.protect).panelHint("电量低于 20% 时，自动结束唤醒")
      } else {
        // A temporarily unavailable battery must not trap an enabled automatic rule.
        if power.autoAC { Toggle("接电时唤醒", isOn: $power.autoAC) }
        if power.autoAC { Button("重新检测电池") { power.reconcile() } }
      }
    }
  }
  private var proposedDuration: Int? {
    if custom { return timing == .minutes ? customMinutes : nil }
    return hovering ?? focusedDuration
  }

  private var customMinutes: Int? {
    guard let value = Int(minutes), (1...1440).contains(value) else { return nil }
    return value
  }

  private var startTitle: String { model.power.active ? "更新计时" : "开始唤醒" }

  private func startMinutes() {
    // Zero is the unlimited preset. Never pass it through from a text field.
    guard let customMinutes else { return }
    model.startPower(customMinutes, display: model.power.keepDisplay)
  }

  private func startUntil(_ day: String?) {
    guard let choice = time.deadline, let day, choice.day(at: .now) == day else {
      let updated = time.refresh()
      model.say(updated == nil ? "该时刻不存在，请换个时间" : "已更新日期，请确认后再启动")
      return
    }
    if model.power.startUntil(choice.end, display: model.power.keepDisplay) {
      model.say("唤醒到 " + choice.end.formatted(date: .abbreviated, time: .shortened))
    } else {
      model.say("无法启动，请检查时间或电量")
    }
  }

  private var customControls: some View {
    TimelineView(.everyMinute) { context in
      let day = time.deadline?.day(at: context.date)
      HStack(spacing: 11) {
        ClaySegments(values: Timing.allCases, selection: $timing) { $0.rawValue }
          .frame(width: 164)
          #if PREVIEW_FIXTURES
            .background(ManagementTarget(kind: .wakeTiming).allowsHitTesting(false))
          #endif
          .onChange(of: timing) { _, mode in
            if mode == .deadline { time.reveal() }
          }
        if timing == .minutes {
          TextField("分钟", text: $minutes)
            .accessibilityLabel("唤醒分钟数").accessibilityHint("1 到 1440 分钟")
            .textFieldStyle(.plain).padding(.horizontal, 9).frame(width: 72, height: 30).bed(10)
            .onSubmit { startMinutes() }
          Text(customMinutes == nil ? "请输入 1–1440 的整数" : "分钟").font(.callout)
        } else {
          Text(day ?? "请确认").font(.callout)
          Menu(String(format: "%02d 时", time.hour)) {
            ForEach(0..<24, id: \.self) { h in
              Button(String(format: "%02d", h)) { time.pick(hour: h) }
            }
          }.clayMenu().fixedSize()
          Menu(String(format: "%02d 分", time.minute)) {
            ForEach(0..<60, id: \.self) { m in
              Button(String(format: "%02d", m)) { time.pick(minute: m) }
            }
          }.clayMenu().fixedSize()
        }
        Spacer(minLength: 0)
        Button("返回") { custom = false }
        if timing == .minutes {
          Button(startTitle) { startMinutes() }
            .buttonStyle(ClayButton(primary: true)).disabled(customMinutes == nil)
            #if PREVIEW_FIXTURES
              .background(ManagementTarget(kind: .wakeStart).allowsHitTesting(false))
            #endif
            .accessibilityHint(customMinutes.map { "持续 \($0) 分钟" } ?? "请输入有效分钟数")
        } else {
          Button(day == nil ? "更新日期" : startTitle) { startUntil(day) }
            .buttonStyle(ClayButton(primary: true))
            #if PREVIEW_FIXTURES
              .background(ManagementTarget(kind: .wakeStart).allowsHitTesting(false))
            #endif
            .accessibilityLabel(
              day.map { "开始唤醒到" + $0 + String(format: "%02d 时 %02d 分", time.hour, time.minute) }
                ?? "重新确认截止时间")
        }
      }
    }
  }

  @ViewBuilder private var durationControls: some View {
    if custom {
      customControls
    } else {
      HStack(spacing: 6) {
        ForEach(Power.presetMinutes, id: \.self) { n in
          let title = n == 0 ? "持续" : WakeMenuTimes.label(n)
          let selected = model.power.selectedMinutes == n
          Button {
            hovering = nil
            model.startPower(n, display: model.power.keepDisplay)
          } label: {
            Text(title).lineLimit(1).font(.callout.monospacedDigit()).frame(maxWidth: .infinity, minHeight: 34)
              .fontWeight(.medium)
              .foregroundStyle(selected ? Color.studioAccent : Color.studioInk)
              .background(selected ? Color.foldOrange.opacity(0.15) : Color.studioDetail.opacity(0.09), in: Capsule())
              .overlay(Capsule().strokeBorder(selected ? Color.studioAccent : .clear))
              .contentShape(Capsule())
          }.buttonStyle(.plain)
            .focused($focusedDuration, equals: n)
            .onHover { inside in
              if inside { hovering = n } else if hovering == n { hovering = nil }
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityLabel((model.power.active ? "重新计时 " : "开始唤醒 ") + title)
            .accessibilityHint(WakePreview.label(minutes: n, active: model.power.active, now: .now))
        }
        Button("自定义…") {
          hovering = nil
          if timing == .deadline { time.refresh() }
          custom = true
        }.fixedSize()
      }
    }
  }

}

@MainActor enum WakePreview {
  static func label(minutes: Int, active: Bool, now: Date, calendar: Calendar = .current) -> String {
    guard minutes > 0 else { return active ? "改为持续唤醒" : "持续唤醒，遵守电源规则" }
    let end = now.addingTimeInterval(TimeInterval(minutes) * 60)
    return (active ? "重新计时至 " : "预计至 ") + Power.cutoff(end, now: now, calendar: calendar)
  }
}

private struct LaunchControls: View {
  @Bindable var settings: LaunchOptions
  let back: (() -> Void)?

  private func refresh() async {
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot") { return }
    #endif
    await settings.refresh()
  }
  var body: some View {
    VStack(spacing: 11) {
      if let back { HStack {
        Button(action: back) { Label("返回", systemImage: "chevron.left") }
        Text("启动与通知").font(.headline)
        Spacer()
      } }
      HStack(spacing: 30) {
        StudioToggleRow("启动时唤醒 1 小时", isOn: $settings.wake)
        StudioToggleRow("自动结束时通知", isOn: Binding(
          get: { settings.notify }, set: { value in Task { await settings.setNotify(value) } })
        ).disabled(settings.asking)
          .panelHint("到期或电量低时提醒，手动停止和退出时不通知")
      }
      if let notificationHint {
        Text(notificationHint).font(.callout).foregroundStyle(Color.studioDetail)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }.frame(maxWidth: .infinity)
      .task { await refresh() }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in Task { await refresh() } }
  }
  private var notificationHint: String? {
    if !settings.notificationError.isEmpty { return settings.notificationError }
    if settings.permission == .denied { return "通知已被关闭。请先在“系统设置 → 通知 → 七巧”中允许，再开启此项。" }
    return nil
  }
}
