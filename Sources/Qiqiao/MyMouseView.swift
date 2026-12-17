#if !QIQIAO_STORE
  import AppKit
  import SwiftUI

  private enum MyMouseTab: String, CaseIterable, Identifiable {
    case buttons = "按键"
    case pointer = "指针与滚轮"
    case hosts = "主机与设备"

    var id: String { rawValue }
    var icon: String {
      switch self {
      case .buttons: "hand.point.up.left"
      case .pointer: "gauge.with.dots.needle.67percent"
      case .hosts: "desktopcomputer"
      }
    }
  }

  /// 「鼠标增强 → 我的罗技鼠标」原生硬件控制与可视化按键自定义页（M1 & M2）
  struct MyMouseView: View {
    @State var controller = MyMouseController()
    let wheel: Wheel
    @Environment(\.dismiss) private var dismiss
    @State private var tab: MyMouseTab = .buttons
    @State private var pendingHostChannel: LogiHostChannel?
    @State private var editingSlot: LogiButtonSlot?
    @State private var hoveredSlot: LogiButtonSlot?
    @State private var draftDPI: Double = 1000
    @State private var draftSmartShift: LogiSmartShiftMode = .auto
    @State private var draftSensitivity: Double = 25

    private let buttonCoordinator = LogiButtonCoordinator.shared
    private let quickDPIOptions = [800, 1000, 1500, 2400, 3200, 4000]

    var body: some View {
      VStack(spacing: 0) {
        headerBar
        Divider().foregroundStyle(Color.studioLine)

        HStack(spacing: 0) {
          sidebarRail
          Divider().foregroundStyle(Color.studioLine)
          mainStage
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        Divider().foregroundStyle(Color.studioLine)
        footerBar
      }
      .frame(width: 820, height: 550)
      .background(Color.cream)
      .foregroundStyle(Color.ink)
      .buttonStyle(ClayButton())
      .task { await controller.loadDetails() }
      .task(id: controller.selectedDevice?.id) {
        // A Bolt receiver can report a paired mouse before its radio wakes.
        // Retry briefly without asking the user to hunt for Refresh.
        for seconds in [2, 4, 8] {
          do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
          guard !Task.isCancelled, controller.selectedDevice?.awake == false,
                !controller.needsPermission, controller.conflictApp == nil else { return }
          if !controller.busy, editingSlot == nil { await controller.refresh(checkingWake: true) }
        }
      }
      .onChange(of: controller.selectedDevice, initial: true) { _, dev in
        guard let dev else { return }
        if let dpi = dev.hardware.dpi { draftDPI = Double(dpi) }
        if let mode = dev.hardware.smartShiftMode { draftSmartShift = mode }
        if let sens = dev.hardware.smartShiftSensitivity { draftSensitivity = Double(sens) }
      }
      .alert(
        "切换到通道 \(pendingHostChannel?.index ?? 1)？",
        isPresented: Binding(
          get: { pendingHostChannel != nil },
          set: { if !$0 { pendingHostChannel = nil } }
        )
      ) {
        Button("取消", role: .cancel) { pendingHostChannel = nil }
        Button("确认切换") {
          guard let channel = pendingHostChannel, let dev = controller.selectedDevice else { return }
          pendingHostChannel = nil
          Task { _ = await controller.switchHost(toChannel: channel.index, on: dev.id) }
        }
      } message: {
        Text("切走后本机将暂时失去该鼠标输入。需要返回本机时，请按鼠标底部的 Easy-Switch 按钮切回原通道，回来后七巧会自动重新识别。")
      }
    }

    // MARK: - Top Header

    private var headerBar: some View {
      HStack(spacing: 12) {
        HStack(spacing: 8) {
          Image(systemName: "computermouse.fill")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Color.studioAccent)
          if controller.devices.count > 1, let selected = controller.selectedDevice {
            Menu {
              ForEach(controller.devices) { dev in
                Button {
                  controller.selectedID = dev.id
                } label: {
                  Text("\(dev.modelName)（\(dev.connection.rawValue)）")
                }
              }
            } label: {
              HStack(spacing: 4) {
                Text(selected.modelName).font(.headline)
                Image(systemName: "chevron.down").font(.caption)
              }
            }
            .buttonStyle(.plain)
          } else {
            Text(controller.selectedDevice?.modelName ?? "我的罗技鼠标")
              .font(.headline)
          }
        }

        if let dev = controller.selectedDevice {
          HStack(spacing: 6) {
            Text(dev.connection.rawValue)
              .font(.caption)
              .padding(.horizontal, 8).padding(.vertical, 3)
              .background(Color.studioPanel, in: Capsule())
              .overlay(Capsule().strokeBorder(Color.studioLine, lineWidth: 0.5))

            if controller.readingDetails {
              ProgressView().controlSize(.small)
              Text("读取中…").font(.caption).foregroundStyle(Color.studioDetail)
            } else if !dev.awake {
              Label("移动鼠标唤醒", systemImage: "moon.zzz.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.orange)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Color.orange.opacity(0.12), in: Capsule())
            } else if let battery = dev.batteryPercent {
              Label("\(battery)%", systemImage: dev.charging ? "bolt.fill" : "battery.100")
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(battery <= 20 ? .orange : Color.ink)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Color.studioPanel, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.studioLine, lineWidth: 0.5))
            }
          }
        }

        Spacer()

        Button {
          Task { await controller.refresh() }
        } label: {
          Label("刷新设备", systemImage: "arrow.clockwise")
        }
        .disabled(controller.busy)

        Button("完成") { dismiss() }
          .buttonStyle(ClayButton(primary: true))
          .keyboardShortcut(.cancelAction)
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 14)
      .background(Color.studioPanel.opacity(0.6))
    }

    // MARK: - Left Sidebar

    private var sidebarRail: some View {
      VStack(alignment: .leading, spacing: 6) {
        ForEach(MyMouseTab.allCases) { item in
          let selected = tab == item
          Button {
            tab = item
          } label: {
            HStack(spacing: 9) {
              Image(systemName: item.icon)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 18)
                .foregroundStyle(selected ? Color.studioAccent : Color.studioDetail)
              Text(item.rawValue)
                .font(.callout.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.ink : Color.studioDetail)
              Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
              RoundedRectangle(cornerRadius: 10)
                .fill(selected ? Color.studioAccent.opacity(0.14) : Color.clear)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 10)
                .strokeBorder(selected ? Color.studioAccent.opacity(0.35) : Color.clear, lineWidth: 1)
            )
          }
          .buttonStyle(.plain)
        }

        Spacer()

        if !controller.devices.isEmpty {
          VStack(alignment: .leading, spacing: 4) {
            Text("已发现 \(controller.devices.count) 台")
              .font(.caption2.weight(.medium))
              .foregroundStyle(Color.studioDetail)
            if buttonCoordinator.interceptorActive {
              Label("侧键与手势键已接管", systemImage: "checkmark.circle.fill")
                .font(.caption2)
                .foregroundStyle(Color.studioAccent)
            }
          }
          .padding(.horizontal, 8)
          .padding(.bottom, 6)
        }
      }
      .padding(12)
      .frame(width: 154)
      .background(Color.studioPanel.opacity(0.35))
    }

    // MARK: - Main Content

    private var mainStage: some View {
      VStack(alignment: .leading, spacing: 12) {
        statusBanners

        if controller.selectedDevice == nil {
          emptyHardwareNotice(controller.readingDetails ? "正在查找鼠标…" : "未找到支持的罗技鼠标，请连接或唤醒后刷新。")
        } else if controller.readingDetails && tab != .buttons {
          VStack(spacing: 14) {
            ProgressView()
            Text(tab == .pointer ? "正在读取指针与滚轮设置…" : "正在读取主机与设备信息…")
              .foregroundStyle(Color.studioDetail)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          switch tab {
          case .buttons:
            ScrollView { buttonsTab.frame(minHeight: (controller.selectedDevice?.visibleSlots.filter(\.onLeft).count ?? 0) > 4 ? 390 : 342) }
              .disabled(controller.readingDetails)
              .allowsHitTesting(!controller.readingDetails)
          case .pointer:
            pointerTab
          case .hosts:
            hostsTab
          }
        }
      }
      .padding(18)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var statusBanners: some View {
      if controller.needsPermission {
        HStack(spacing: 10) {
          Image(systemName: "hand.raised.fill").foregroundStyle(Color.studioAccent)
          Text("需要「输入监控」权限才能自动发现并调节罗技鼠标硬件与手势键。")
            .font(.callout)
          Spacer()
          Button("打开系统设置…") {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
              NSWorkspace.shared.open(url)
            }
          }
        }
        .padding(10)
        .background(Color.studioAccent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
      }

      if let conflict = controller.conflictApp {
        HStack(spacing: 10) {
          Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
          Text("检测到「\(conflict)」正在运行。为避免争抢硬件，七巧已自动暂停写入与手势键接管；退出该软件后刷新即可由七巧直控。")
            .font(.caption)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
      }
    }

    // MARK: - Tab 1: Interactive Visual Mouse Buttons Diagram

    private var buttonsTab: some View {
      VStack(alignment: .leading, spacing: 12) {
        VStack(alignment: .leading, spacing: 3) {
          Text("按键自定义")
            .font(.subheadline.weight(.semibold))
          Text(controller.readingDetails ? "正在读取可自定义按键，稍后即可设置动作。" : "点图中圆点或卡片设置动作。中键和侧键规则对所有鼠标生效。")
            .font(.caption)
            .foregroundStyle(Color.studioDetail)
        }

        let device = controller.selectedDevice
        let shell = device?.shell ?? .generic
        let controls = device?.visibleSlots ?? []
        GeometryReader { geo in
          let size = geo.size
          let scale = min((size.height - 12) / 280, size.width / 550)
          let width = min(165, size.width * 0.265)
          let center = CGPoint(x: size.width / 2, y: size.height / 2)
          ZStack {
            MousePortrait(shell: shell, awake: controller.readingDetails || device?.awake == true, highlighted: editingSlot ?? hoveredSlot)
              .frame(width: 200 * scale, height: 280 * scale)
              .position(center)
            ForEach([true, false], id: \.self) { left in
              let column = controls.filter { $0.onLeft == left }.sorted { shell.point($0).y < shell.point($1).y }
              ForEach(Array(column.enumerated()), id: \.element) { i, slot in
                let local = shell.point(slot)
                let mark = CGPoint(x: center.x + (local.x - 100) * scale, y: center.y + (local.y - 140) * scale)
                let step = min(76, (size.height - 8) / CGFloat(column.count))
                let row = center.y + (CGFloat(i) - CGFloat(column.count - 1) / 2) * step
                let x = left ? width + 12 : size.width - width - 12
                let active = hoveredSlot == slot || editingSlot == slot
                Path { path in
                  path.move(to: CGPoint(x: x, y: row))
                  path.addCurve(to: mark, control1: CGPoint(x: (x + mark.x) / 2, y: row),
                    control2: CGPoint(x: (x + mark.x) / 2, y: mark.y))
                }
                .stroke(active ? Color.studioAccent : Color.studioDetail.opacity(0.64), lineWidth: active ? 1.8 : 1)
                .allowsHitTesting(false)
                slotCard(slot)
                  .frame(width: width)
                  .position(x: x + (left ? -width / 2 : width / 2), y: row)
                anchorDot(for: slot, at: mark)
              }
            }
          }
        }
        .frame(minHeight: 255)
        .background(Color.studioPanel.opacity(0.52), in: RoundedRectangle(cornerRadius: 16))
        .onChange(of: device?.id) { _, _ in
          editingSlot = nil
          hoveredSlot = nil
        }
        if let device, !device.hardware.gamingSlots.isEmpty {
          VStack(alignment:.leading,spacing:8) {
            Text("扩展按键").font(.subheadline.bold())
            Text("编号来自鼠标上报的物理槽位。设置后七巧会临时接管板载模式，额外按键以最后设置的鼠标为准。恢复全部默认动作或退出七巧即可释放。")
              .font(.caption).foregroundStyle(Color.studioDetail)
            LazyVGrid(columns:[GridItem(.adaptive(minimum:170))]) {
              ForEach(device.hardware.gamingSlots,id: \.self) { key in
                let current = buttonCoordinator.gameAction(key,device:device)
                Menu("按键 \(key + 1) · \(current.title)") {
                  ForEach(LogiButtonAction.allCases.filter { device.allows($0) }) { option in
                    Button(option.title) { buttonCoordinator.setGameAction(option,key:key,device:device) }
                  }
                }.disabled(controller.busy || controller.conflictApp != nil || !device.awake)
              }
            }
          }
        }
      }
    }

    private func anchorDot(for slot: LogiButtonSlot, at point: CGPoint) -> some View {
      let active = hoveredSlot == slot || editingSlot == slot
      return Circle()
        .fill(active ? Color.studioAccent : Color.cream)
        .frame(width: active ? 11 : 8, height: active ? 11 : 8)
        .overlay(
          Circle().strokeBorder(active ? Color.cream : Color.ink.opacity(0.65), lineWidth: 1.8)
        )
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        .frame(width: 22, height: 22)
        .contentShape(Circle())
        .onTapGesture { editingSlot = slot }
        .accessibilityLabel(slot.title)
        .onHover { inside in hoveredSlot = inside ? slot : (hoveredSlot == slot ? nil : hoveredSlot) }
        .position(point)
    }

    private func slotCard(_ slot: LogiButtonSlot) -> some View {
      let active = hoveredSlot == slot || editingSlot == slot
      let currentAction = buttonCoordinator.action(for: slot, buttons: wheel.buttons,device:controller.selectedDevice)
      let subtitle: String = {
        if slot.isWheelSlot {
          return wheel.horizontal ? "水平滚动（已反向）" : "水平滚动"
        }
        if currentAction == .systemDefault && slot == .modeShift { return "设备默认" }
        return currentAction == .systemDefault ? slot.defaultSummary : currentAction.title
      }()
      let badge: String? = slot.isWheelSlot ? (wheel.smoothX ? "平滑" : nil) : currentAction.detailBadge

      return Button {
        editingSlot = slot
      } label: {
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 4) {
            Text(slot.shortLabel)
              .font(.caption2)
              .foregroundStyle(Color.studioDetail)
            Spacer()
            if let badge {
              Text(badge)
                .font(.caption2.monospaced().weight(.medium))
                .foregroundStyle(Color.studioAccent)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(Color.studioAccent.opacity(0.12), in: Capsule())
            }
          }
          HStack(spacing: 6) {
            Image(systemName: slot.isWheelSlot ? slot.systemImage : currentAction.icon)
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(currentAction == .systemDefault && !slot.isWheelSlot ? Color.studioDetail : Color.studioAccent)
            Text(subtitle)
              .font(.callout.weight(.medium))
              .lineLimit(1)
            Spacer()
            Image(systemName: "chevron.right")
              .font(.caption2)
              .foregroundStyle(Color.studioDetail.opacity(0.7))
          }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
          RoundedRectangle(cornerRadius: 10)
            .fill(Color.cream)
            .shadow(color: .black.opacity(active ? 0.10 : 0.04), radius: active ? 6 : 2, y: 1)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 10)
            .strokeBorder(active ? Color.studioAccent : Color.studioLine, lineWidth: active ? 1.5 : 0.75)
        )
      }
      .buttonStyle(.plain)
      .onHover { inside in hoveredSlot = inside ? slot : (hoveredSlot == slot ? nil : hoveredSlot) }
      .popover(
        isPresented: Binding(
          get: { editingSlot == slot },
          set: { if !$0 && editingSlot == slot { editingSlot = nil } }
        ),
        arrowEdge: slot.onLeft ? .trailing : .leading
      ) {
        slotEditorPopover(for: slot)
      }
    }

    @ViewBuilder
    private func slotEditorPopover(for slot: LogiButtonSlot) -> some View {
      if slot.isWheelSlot {
        @Bindable var w = wheel
        VStack(alignment: .leading, spacing: 10) {
          Text("拇指滚轮设置").font(.headline)
          Toggle("横向滚动反向", isOn: $w.horizontal)
          Toggle("横向平滑滚动", isOn: $w.smoothX)
          Text("随主界面滚轮增强开关同步生效，不改变触控板方向。")
            .font(.caption).foregroundStyle(Color.studioDetail)
        }
        .padding(14)
        .frame(width: 240)
        .background(Color.cream)
      } else {
        let current = buttonCoordinator.action(for: slot, buttons: wheel.buttons,device:controller.selectedDevice)
        let options = LogiButtonAction.options(for: slot).filter { controller.selectedDevice?.allows($0) ?? !$0.hardwareAction }
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Text(slot.title).font(.headline)
            Spacer()
            if slot.requiresHIDPPDivert {
              Text("HID++ 直连")
                .font(.caption2)
                .foregroundStyle(Color.studioAccent)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Color.studioAccent.opacity(0.12), in: Capsule())
            }
          }
          Divider()
          ScrollView {
            VStack(spacing: 3) {
              ForEach(options) { opt in
                let isSelected = current == opt
                Button {
                  buttonCoordinator.setAction(opt, for: slot, buttons: wheel.buttons, device: controller.selectedDevice)
                  editingSlot = nil
                } label: {
                  HStack(spacing: 8) {
                    Image(systemName: opt.icon)
                      .frame(width: 16)
                      .foregroundStyle(isSelected ? Color.studioAccent : Color.studioDetail)
                    Text(opt.title).font(.callout)
                    Spacer()
                    if let badge = opt.detailBadge {
                      Text(badge).font(.caption2.monospaced()).foregroundStyle(Color.studioDetail)
                    }
                    if isSelected {
                      Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(Color.studioAccent)
                    }
                  }
                  .padding(.horizontal, 8)
                  .padding(.vertical, 6)
                  .background(
                    RoundedRectangle(cornerRadius: 7)
                      .fill(isSelected ? Color.studioAccent.opacity(0.12) : Color.clear)
                  )
                }
                .buttonStyle(.plain)
              }
            }
          }
          .frame(maxHeight: 260)

          if slot.standardButtonNumber != nil {
            Divider()
            Button {
              editingSlot = nil
              dismiss()
              wheel.buttons.editing = true
            } label: {
              HStack {
                Image(systemName: "ellipsis.circle")
                Text("自定义快捷键、按应用覆盖或本机脚本…")
                  .font(.caption)
              }
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.studioAccent)
            .padding(.top, 2)
          }
        }
        .padding(14)
        .frame(width: 264)
        .background(Color.cream)
      }
    }

    // MARK: - Tab 2: Pointer & SmartShift Hardware Controls

    private var pointerTab: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          if let device = controller.selectedDevice {
            if !device.awake {
              HStack(spacing: 8) {
                Image(systemName: "moon.zzz.fill").foregroundStyle(.orange)
                Text("设备当前已休眠，请移动一下鼠标再点右上角「刷新设备」。")
                  .font(.callout)
              }
              .padding(10)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            }

            if device.supportedHIDPP {
              if controller.canRestoreBaseline(for: device.id) {
                Button("恢复改前设置") {
                  Task { _ = await controller.restoreBaseline(for: device.id) }
                }.disabled(controller.busy || !device.awake || controller.conflictApp != nil)
              }
              if let rate = device.hardware.rate {
                HStack {
                  VStack(alignment:.leading) {
                    Text("回报率").font(.subheadline.weight(.semibold))
                    Text("更高的回报率会增加耗电和系统负载。").font(.caption).foregroundStyle(Color.studioDetail)
                  }
                  Spacer()
                  Menu("\(rate) Hz") {
                    ForEach(device.hardware.rates.keys.sorted(),id: \.self) { hz in
                      Button("\(hz) Hz") { Task { await controller.applyRate(hz,to:device.id) } }
                    }
                  }.fixedSize().disabled(controller.busy || !device.awake || controller.conflictApp != nil)
                }.padding(14).background(Color.studioPanel,in:RoundedRectangle(cornerRadius:12))
              }
              if !device.canSetDPI && device.hardware.smartShiftMode == nil && device.hardware.rate == nil && device.awake {
                emptyHardwareNotice("当前连接未报告可调的 DPI、回报率或滚轮模式。仍可在鼠标增强中调整滚动手感。")
              }
              if device.canSetDPI {
                VStack(alignment: .leading, spacing: 10) {
                  HStack {
                    VStack(alignment: .leading, spacing: 2) {
                      Text("硬件 DPI（指针灵敏度）").font(.subheadline.weight(.semibold))
                      Text("范围 \(device.hardware.dpiMin)–\(device.hardware.dpiMax)，写入后自动从硬件回读确认")
                        .font(.caption).foregroundStyle(Color.studioDetail)
                    }
                    Spacer()
                    Text("\(Int(draftDPI)) DPI")
                      .font(.title3.monospacedDigit().weight(.semibold))
                      .foregroundStyle(Color.studioAccent)
                  }

                  let levels = device.hardware.dpiLevels
                  if levels.count > 1 {
                    Slider(value: Binding(
                      get: { Double(levels.firstIndex(of:Int(draftDPI)) ?? 0) },
                      set: { draftDPI = Double(levels[min(levels.count-1,max(0,Int($0.rounded())))]) }
                    ), in: 0...Double(levels.count-1), step:1)
                  .disabled(controller.busy || !device.awake || controller.conflictApp != nil)

                  }
                  HStack(spacing: 6) {
                    ForEach(quickDPIOptions.filter { levels.contains($0) }, id: \.self) { val in
                      let hit = Int(draftDPI) == val
                      Button("\(val)") {
                        draftDPI = Double(val)
                        Task { _ = await controller.applyDPI(val, to: device.id) }
                      }
                      .font(.caption.monospacedDigit())
                      .padding(.horizontal, 8).padding(.vertical, 4)
                      .background(
                        Capsule().fill(hit ? Color.studioAccent.opacity(0.16) : Color.cream)
                      )
                      .overlay(
                        Capsule().strokeBorder(hit ? Color.studioAccent : Color.studioLine, lineWidth: hit ? 1.2 : 0.6)
                      )
                      .buttonStyle(.plain)
                      .disabled(controller.busy || !device.awake || controller.conflictApp != nil)
                    }
                    Spacer()
                    Button("应用 DPI") {
                      Task { _ = await controller.applyDPI(Int(draftDPI), to: device.id) }
                    }
                    .buttonStyle(ClayButton(primary: true))
                    .disabled(controller.busy || !device.awake || controller.conflictApp != nil)
                  }

                  Divider()
                  HStack(spacing: 8) {
                    Text("按键循环预设档位：").font(.caption).foregroundStyle(Color.studioDetail)
                    Text(buttonCoordinator.profile.dpiPresets.map(String.init).joined(separator: " / ") + " DPI")
                      .font(.caption.monospacedDigit().weight(.medium))
                    Spacer()
                    Button("加入当前值") {
                      var list = buttonCoordinator.profile.dpiPresets
                      let cur = Int(draftDPI)
                      if !list.contains(cur) { list.append(cur) }
                      if list.count > 4 { list.removeFirst() }
                      buttonCoordinator.updateDPIPresets(list)
                    }
                    .font(.caption)
                    Button("重置默认") {
                      buttonCoordinator.updateDPIPresets([1000, 1500, 2400])
                    }
                    .font(.caption)
                  }
                }
                .padding(14)
                .background(Color.studioPanel.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.studioLine, lineWidth: 0.75))
              }

              if device.hardware.smartShiftMode != nil {
                VStack(alignment: .leading, spacing: 10) {
                  HStack {
                    VStack(alignment: .leading, spacing: 2) {
                      Text("SmartShift 电磁滚轮").font(.subheadline.weight(.semibold))
                      Text("硬件滚轮棘轮/无极切换独立于七巧软件平滑滚动，不会叠加冲突")
                        .font(.caption).foregroundStyle(Color.studioDetail)
                    }
                    Spacer()
                  }

                  Picker("模式", selection: $draftSmartShift) {
                    ForEach(LogiSmartShiftMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                  }
                  .pickerStyle(.segmented).labelsHidden()
                  .disabled(controller.busy || !device.awake || controller.conflictApp != nil)

                  if draftSmartShift == .auto {
                    HStack {
                      Text("自动切换灵敏度").font(.callout)
                      Slider(value: $draftSensitivity, in: 1...100, step: 1)
                        .disabled(controller.busy || !device.awake || controller.conflictApp != nil)
                      Text("\(Int(draftSensitivity))").monospacedDigit().frame(width: 30)
                    }
                  }

                  HStack {
                    Spacer()
                    Button("应用滚轮模式") {
                      Task {
                        _ = await controller.applySmartShift(
                          mode: draftSmartShift, sensitivity: Int(draftSensitivity), to: device.id)
                      }
                    }
                    .buttonStyle(ClayButton(primary: true))
                    .disabled(controller.busy || !device.awake || controller.conflictApp != nil)
                  }
                }
                .padding(14)
                .background(Color.studioPanel.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.studioLine, lineWidth: 0.75))
              }
            } else {
              emptyHardwareNotice(device.firmwareNote)
            }
          } else {
            emptyHardwareNotice("未发现支持 HID++ 硬件直控的罗技鼠标。通用滚轮增强与中键/侧键映射仍可正常使用。")
          }
        }
      }
    }

    // MARK: - Tab 3: Easy-Switch Hosts & Device Info

    private var hostsTab: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          if let device = controller.selectedDevice {
            let paired = device.hostChannels.filter(\.paired)
            if device.capabilities.contains(.changeHost) && !paired.isEmpty {
              VStack(alignment: .leading, spacing: 10) {
                Text("Easy-Switch 主机切换").font(.subheadline.weight(.semibold))
                Text("仅列出已配对通道。切走后如需回到本机，按鼠标底部 Easy-Switch 按钮切回原通道即可自动重新识别。")
                  .font(.caption).foregroundStyle(Color.studioDetail)

                VStack(spacing: 8) {
                  ForEach(paired) { ch in
                    HStack(spacing: 12) {
                      ZStack {
                        Circle()
                          .fill(ch.current ? Color.studioAccent : Color.cream)
                          .frame(width: 28, height: 28)
                          .overlay(Circle().strokeBorder(ch.current ? Color.studioAccent : Color.studioLine, lineWidth: 1))
                        Text("\(ch.index)")
                          .font(.callout.bold())
                          .foregroundStyle(ch.current ? Color.white : Color.ink)
                      }
                      VStack(alignment: .leading, spacing: 2) {
                        Text(ch.name).font(.callout.weight(.medium))
                        Text(ch.current ? "当前连接主机" : "已配对 · 点击立即切换")
                          .font(.caption).foregroundStyle(ch.current ? Color.studioAccent : Color.studioDetail)
                      }
                      Spacer()
                      if ch.current {
                        Text("当前")
                          .font(.caption.weight(.medium))
                          .foregroundStyle(Color.studioAccent)
                          .padding(.horizontal, 10).padding(.vertical, 4)
                          .background(Color.studioAccent.opacity(0.12), in: Capsule())
                      } else {
                        Button("切换到此主机") {
                          pendingHostChannel = ch
                        }
                        .disabled(controller.busy || !device.awake || controller.conflictApp != nil)
                      }
                    }
                    .padding(12)
                    .background(Color.cream, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                      RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(ch.current ? Color.studioAccent.opacity(0.6) : Color.studioLine, lineWidth: ch.current ? 1.2 : 0.6)
                    )
                  }
                }
              }
              .padding(14)
              .background(Color.studioPanel.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
              .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.studioLine, lineWidth: 0.75))
            }

            VStack(alignment: .leading, spacing: 8) {
              Text("设备信息").font(.subheadline.weight(.semibold))
              infoRow("型号", device.modelName)
              if let mv = device.hardware.millivolts { infoRow("电池电压", "\(mv) mV") }
              infoRow("连接方式", device.connection.rawValue + (device.slotIndex.map { " · 槽位 \($0)" } ?? ""))
              infoRow("状态", device.awake ? "在线" : "已休眠")
              if let battery = device.batteryPercent {
                infoRow("电量", "\(battery)%\(device.charging ? "（充电中）" : "")")
              }
              if let dpi = device.hardware.dpi {
                infoRow("当前硬件 DPI", "\(dpi) DPI")
              }
              Text(device.firmwareNote)
                .font(.caption)
                .foregroundStyle(Color.studioDetail)
                .padding(.top, 4)
            }
            .padding(14)
            .background(Color.studioPanel.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.studioLine, lineWidth: 0.75))
          } else {
            emptyHardwareNotice("未发现罗技设备。连接 Logi Bolt / Unifying 接收器或蓝牙后点击「刷新设备」。")
          }
        }
      }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
      HStack {
        Text(label).font(.callout).foregroundStyle(Color.studioDetail)
        Spacer()
        Text(value).font(.callout.weight(.medium))
      }
    }

    private func emptyHardwareNotice(_ text: String) -> some View {
      VStack(spacing: 10) {
        Image(systemName: "computermouse").font(.largeTitle).foregroundStyle(Color.studioDetail)
        Text(text).font(.callout).foregroundStyle(Color.studioDetail).multilineTextAlignment(.center)
      }
      .frame(maxWidth: .infinity)
      .padding(32)
      .background(Color.studioPanel.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Footer

    private var footerBar: some View {
      HStack {
        Text(controller.readingDetails ? "正在读取硬件参数，若鼠标已休眠，请移动鼠标唤醒。" : controller.statusMessage.isEmpty ? "无需安装 Options+ 或外部工具，直接通过本机 HID++ 通信" : controller.statusMessage)
          .font(.caption)
          .foregroundStyle(Color.studioDetail)
          .lineLimit(1)
        Spacer()
        Text("开源致谢：交互灵感参考 OpenLogi (MIT)")
          .font(.caption2)
          .foregroundStyle(Color.studioDetail.opacity(0.75))
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 10)
      .background(Color.studioPanel.opacity(0.4))
    }
  }

#endif
