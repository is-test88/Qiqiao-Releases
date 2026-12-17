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

  /// 「鼠标增强 → 我的鼠标」原生硬件控制与可视化按键自定义页（M1 & M2）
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
      .task { await controller.refresh() }
      .onChange(of: controller.selectedDevice) { _, dev in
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
            Text(controller.selectedDevice?.modelName ?? "我的鼠标")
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

            if !dev.awake {
              Label("已休眠", systemImage: "moon.zzz.fill")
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

        switch tab {
        case .buttons:
          buttonsTab
        case .pointer:
          pointerTab
        case .hosts:
          hostsTab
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
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            Text("按键自定义")
              .font(.subheadline.weight(.semibold))
            Text("点击任意按键卡片直接指定动作；中键与侧键支持在「中键与侧键」中按应用覆盖和绑定本机脚本。")
              .font(.caption)
              .foregroundStyle(Color.studioDetail)
          }
          Spacer()
          Button {
            dismiss()
            wheel.buttons.editing = true
          } label: {
            Label("按应用规则与脚本…", systemImage: "slider.horizontal.below.rectangle")
              .font(.caption)
          }
        }

        // Visual diagram canvas with left callouts, sculptural MX Master vector mouse, right callouts
        ZStack {
          RoundedRectangle(cornerRadius: 14)
            .fill(Color.studioPanel.opacity(0.65))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.studioLine, lineWidth: 0.75))

          GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let cardW: CGFloat = 178
            let mouseCenterX = w * 0.5
            let mouseCenterY = h * 0.51

            // Callout leader lines drawn cleanly behind cards and mouse dots
            Canvas { ctx, _ in
              let leftX = 16 + cardW
              let rightX = w - 16 - cardW
              let pairs: [(LogiButtonSlot, CGPoint, CGPoint)] = [
                (.forward, CGPoint(x: leftX, y: h * 0.31), CGPoint(x: mouseCenterX - 38, y: mouseCenterY - 22)),
                (.back, CGPoint(x: leftX, y: h * 0.53), CGPoint(x: mouseCenterX - 36, y: mouseCenterY + 6)),
                (.gesture, CGPoint(x: leftX, y: h * 0.75), CGPoint(x: mouseCenterX - 58, y: mouseCenterY + 34)),
                (.middle, CGPoint(x: rightX, y: h * 0.25), CGPoint(x: mouseCenterX + 2, y: mouseCenterY - 78)),
                (.modeShift, CGPoint(x: rightX, y: h * 0.48), CGPoint(x: mouseCenterX + 4, y: mouseCenterY - 28)),
                (.thumbWheel, CGPoint(x: rightX, y: h * 0.71), CGPoint(x: mouseCenterX - 24, y: mouseCenterY - 6)),
              ]
              for (slot, start, end) in pairs {
                let active = hoveredSlot == slot || editingSlot == slot
                var path = Path()
                path.move(to: start)
                let midX = start.x < end.x ? min(start.x + 26, end.x - 16) : max(start.x - 26, end.x + 16)
                path.addLine(to: CGPoint(x: midX, y: start.y))
                path.addLine(to: CGPoint(x: midX, y: end.y))
                path.addLine(to: end)
                ctx.stroke(
                  path,
                  with: .color(active ? Color.studioAccent : Color.studioDetail.opacity(0.32)),
                  lineWidth: active ? 1.8 : 1.0
                )
              }
            }

            // Original sculptural vector top-down ergonomic mouse silhouette
            ErgonomicMouseVectorView(
              highlighted: editingSlot ?? hoveredSlot,
              awake: controller.selectedDevice?.awake ?? true
            )
            .frame(width: 196, height: 274)
            .position(x: mouseCenterX, y: mouseCenterY)

            // Interactive anchor dots on top of mouse silhouette
            anchorDot(for: .forward, at: CGPoint(x: mouseCenterX - 38, y: mouseCenterY - 22))
            anchorDot(for: .back, at: CGPoint(x: mouseCenterX - 36, y: mouseCenterY + 6))
            anchorDot(for: .gesture, at: CGPoint(x: mouseCenterX - 58, y: mouseCenterY + 34))
            anchorDot(for: .middle, at: CGPoint(x: mouseCenterX + 2, y: mouseCenterY - 78))
            anchorDot(for: .modeShift, at: CGPoint(x: mouseCenterX + 4, y: mouseCenterY - 28))
            anchorDot(for: .thumbWheel, at: CGPoint(x: mouseCenterX - 24, y: mouseCenterY - 6))

            // Left column button cards
            slotCard(.forward)
              .frame(width: cardW)
              .position(x: 16 + cardW / 2, y: h * 0.31)
            slotCard(.back)
              .frame(width: cardW)
              .position(x: 16 + cardW / 2, y: h * 0.53)
            slotCard(.gesture)
              .frame(width: cardW)
              .position(x: 16 + cardW / 2, y: h * 0.75)

            // Right column button cards
            slotCard(.middle)
              .frame(width: cardW)
              .position(x: w - 16 - cardW / 2, y: h * 0.25)
            slotCard(.modeShift)
              .frame(width: cardW)
              .position(x: w - 16 - cardW / 2, y: h * 0.48)
            slotCard(.thumbWheel)
              .frame(width: cardW)
              .position(x: w - 16 - cardW / 2, y: h * 0.71)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .position(point)
        .onTapGesture { editingSlot = slot }
        .onHover { inside in hoveredSlot = inside ? slot : (hoveredSlot == slot ? nil : hoveredSlot) }
    }

    private func slotCard(_ slot: LogiButtonSlot) -> some View {
      let active = hoveredSlot == slot || editingSlot == slot
      let currentAction = buttonCoordinator.action(for: slot, buttons: wheel.buttons)
      let subtitle: String = {
        if slot.isWheelSlot {
          return wheel.horizontal ? "水平滚动（已反向）" : "水平滚动"
        }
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
        arrowEdge: (slot == .forward || slot == .back || slot == .gesture) ? .trailing : .leading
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
        let current = buttonCoordinator.action(for: slot, buttons: wheel.buttons)
        let options = LogiButtonAction.options(for: slot)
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
                  buttonCoordinator.setAction(opt, for: slot, buttons: wheel.buttons)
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
              if device.capabilities.contains(.adjustableDPI) {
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

                  Slider(
                    value: $draftDPI,
                    in: Double(device.hardware.dpiMin)...Double(device.hardware.dpiMax),
                    step: Double(max(50, device.hardware.dpiStep))
                  )
                  .disabled(controller.busy || !device.awake || controller.conflictApp != nil)

                  HStack(spacing: 6) {
                    ForEach(quickDPIOptions.filter { $0 >= device.hardware.dpiMin && $0 <= device.hardware.dpiMax }, id: \.self) { val in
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

              if device.capabilities.contains(.smartShiftEnhanced) || device.capabilities.contains(.smartShift) {
                VStack(alignment: .leading, spacing: 10) {
                  HStack {
                    VStack(alignment: .leading, spacing: 2) {
                      Text("SmartShift 电磁滚轮").font(.subheadline.weight(.semibold))
                      Text("硬件滚轮棘轮/无极切换独立于七巧软件平滑滚动，不会叠加冲突")
                        .font(.caption).foregroundStyle(Color.studioDetail)
                    }
                    Spacer()
                    if controller.canRestoreBaseline(for: device.id) {
                      Button("恢复改前设置") {
                        Task { _ = await controller.restoreBaseline(for: device.id) }
                      }
                      .disabled(controller.busy || controller.conflictApp != nil)
                    }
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
        Text(controller.statusMessage.isEmpty ? "无需安装 Options+ 或外部工具，直接通过本机 HID++ 通信" : controller.statusMessage)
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

  /// 100% original SwiftUI vector illustration of an ergonomic MX-style mouse in Qiqiao's warm studio aesthetic.
  private struct ErgonomicMouseVectorView: View {
    let highlighted: LogiButtonSlot?
    let awake: Bool

    var body: some View {
      Canvas { ctx, size in
        let w = size.width
        let h = size.height
        let cx = w * 0.52

        // Soft ground shadow
        let shadowRect = CGRect(x: w * 0.14, y: h * 0.08, width: w * 0.74, height: h * 0.88)
        ctx.fill(
          Path(ellipseIn: shadowRect).offsetBy(dx: 0, dy: 8),
          with: .color(.black.opacity(0.12))
        )

        // Sculpted ergonomic body with left thumb wing
        var bodyPath = Path()
        bodyPath.move(to: CGPoint(x: cx - 44, y: h * 0.07))
        bodyPath.addCurve(
          to: CGPoint(x: cx + 46, y: h * 0.09),
          control1: CGPoint(x: cx - 18, y: h * 0.01),
          control2: CGPoint(x: cx + 22, y: h * 0.01)
        )
        bodyPath.addCurve(
          to: CGPoint(x: cx + 64, y: h * 0.62),
          control1: CGPoint(x: cx + 66, y: h * 0.22),
          control2: CGPoint(x: cx + 70, y: h * 0.44)
        )
        bodyPath.addCurve(
          to: CGPoint(x: cx - 4, y: h * 0.96),
          control1: CGPoint(x: cx + 56, y: h * 0.84),
          control2: CGPoint(x: cx + 26, y: h * 0.96)
        )
        bodyPath.addCurve(
          to: CGPoint(x: cx - 78, y: h * 0.64),
          control1: CGPoint(x: cx - 42, y: h * 0.95),
          control2: CGPoint(x: cx - 78, y: h * 0.82)
        )
        bodyPath.addCurve(
          to: CGPoint(x: cx - 54, y: h * 0.34),
          control1: CGPoint(x: cx - 78, y: h * 0.48),
          control2: CGPoint(x: cx - 64, y: h * 0.40)
        )
        bodyPath.addCurve(
          to: CGPoint(x: cx - 44, y: h * 0.07),
          control1: CGPoint(x: cx - 52, y: h * 0.20),
          control2: CGPoint(x: cx - 52, y: h * 0.12)
        )
        bodyPath.closeSubpath()

        let bodyGrad = Gradient(colors: [
          Color(red: 0.26, green: 0.27, blue: 0.29),
          Color(red: 0.19, green: 0.20, blue: 0.22),
          Color(red: 0.14, green: 0.15, blue: 0.17),
        ])
        ctx.fill(
          bodyPath,
          with: .linearGradient(bodyGrad, startPoint: CGPoint(x: cx - 40, y: 0), endPoint: CGPoint(x: cx + 50, y: h))
        )
        ctx.stroke(bodyPath, with: .color(.white.opacity(0.14)), lineWidth: 1.2)

        // Thumb rest gesture contour highlight
        var thumbWing = Path()
        thumbWing.move(to: CGPoint(x: cx - 54, y: h * 0.44))
        thumbWing.addCurve(
          to: CGPoint(x: cx - 52, y: h * 0.78),
          control1: CGPoint(x: cx - 78, y: h * 0.54),
          control2: CGPoint(x: cx - 76, y: h * 0.70)
        )
        thumbWing.addCurve(
          to: CGPoint(x: cx - 44, y: h * 0.56),
          control1: CGPoint(x: cx - 46, y: h * 0.74),
          control2: CGPoint(x: cx - 42, y: h * 0.64)
        )
        thumbWing.closeSubpath()
        ctx.fill(
          thumbWing,
          with: .color(highlighted == .gesture ? Color.studioAccent.opacity(0.32) : .white.opacity(0.05))
        )

        // Left/Right click split seam
        var seam = Path()
        seam.move(to: CGPoint(x: cx - 2, y: h * 0.03))
        seam.addLine(to: CGPoint(x: cx - 2, y: h * 0.36))
        ctx.stroke(seam, with: .color(.black.opacity(0.45)), lineWidth: 1.2)

        // Main metallic MagSpeed scroll wheel (Middle button)
        let wheelRect = CGRect(x: cx - 10, y: h * 0.11, width: 16, height: 48)
        let wheelPath = Path(roundedRect: wheelRect, cornerRadius: 7)
        let wheelGrad = Gradient(colors: [
          Color(white: 0.80), Color(white: 0.52), Color(white: 0.72), Color(white: 0.36),
        ])
        ctx.fill(wheelPath, with: .linearGradient(wheelGrad, startPoint: CGPoint(x: wheelRect.minX, y: wheelRect.minY), endPoint: CGPoint(x: wheelRect.maxX, y: wheelRect.maxY)))
        if highlighted == .middle {
          ctx.stroke(wheelPath, with: .color(Color.studioAccent), lineWidth: 2)
        }

        // Top mode-shift / DPI button
        let modeRect = CGRect(x: cx - 6, y: h * 0.34, width: 9, height: 22)
        let modePath = Path(roundedRect: modeRect, cornerRadius: 4)
        ctx.fill(modePath, with: .color(highlighted == .modeShift ? Color.studioAccent : Color(white: 0.12)))
        ctx.stroke(modePath, with: .color(.white.opacity(0.20)), lineWidth: 0.8)

        // Side metallic thumb wheel
        let thumbWheelRect = CGRect(x: cx - 34, y: h * 0.42, width: 11, height: 34)
        let thumbWheelPath = Path(roundedRect: thumbWheelRect, cornerRadius: 4.5)
        ctx.fill(thumbWheelPath, with: .linearGradient(wheelGrad, startPoint: CGPoint(x: thumbWheelRect.minX, y: thumbWheelRect.minY), endPoint: CGPoint(x: thumbWheelRect.maxX, y: thumbWheelRect.maxY)))
        if highlighted == .thumbWheel {
          ctx.stroke(thumbWheelPath, with: .color(Color.studioAccent), lineWidth: 2)
        }

        // Forward (top side) & Back (bottom side) buttons
        let fwdRect = CGRect(x: cx - 44, y: h * 0.38, width: 7, height: 22)
        let backRect = CGRect(x: cx - 43, y: h * 0.48, width: 7, height: 22)
        ctx.fill(Path(roundedRect: fwdRect, cornerRadius: 3), with: .color(highlighted == .forward ? Color.studioAccent : Color(white: 0.34)))
        ctx.fill(Path(roundedRect: backRect, cornerRadius: 3), with: .color(highlighted == .back ? Color.studioAccent : Color(white: 0.34)))

        // Status LED indicator
        let ledRect = CGRect(x: cx - 31, y: h * 0.58, width: 4, height: 10)
        ctx.fill(Path(roundedRect: ledRect, cornerRadius: 2), with: .color(awake ? Color.green.opacity(0.85) : Color.orange.opacity(0.75)))
      }
    }
  }
#endif
