#if !QIQIAO_STORE
  import AppKit
  import SwiftUI

  private extension LogiDevice {
    var pairedHosts: [LogiHostChannel] {
      supportedHIDPP && capabilities.contains(.changeHost) ? hostChannels.filter(\.paired) : []
    }

    var showsDeviceInfo: Bool {
      hardware.millivolts != nil || hardware.dpi != nil || slotIndex.map { (1...6).contains($0) } == true
    }
  }

  private enum MyMouseTab: String, Identifiable {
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
    @State private var pendingHost: LogiHostSwitch?
    @State private var editingSlot: LogiButtonSlot?
    @State private var hoveredSlot: LogiButtonSlot?
    @State private var draftDPI: Double = 1000
    @State private var draftSmartShift: LogiSmartShiftMode = .auto
    @State private var draftSensitivity: Double = 25

    private let buttonCoordinator = LogiButtonCoordinator.shared
    private let quickDPIOptions = [800, 1000, 1500, 2400, 3200, 4000]

    private var availableTabs: [MyMouseTab] {
      var tabs: [MyMouseTab] = [.buttons]
      guard let device = controller.selectedDevice else { return tabs }
      if device.supportedHIDPP && (device.canSetDPI || device.hardware.smartShiftMode != nil
        || device.hardware.rate != nil || controller.canRestoreBaseline(for: device.id)) {
        tabs.append(.pointer)
      }
      if device.showsDeviceInfo || !device.pairedHosts.isEmpty { tabs.append(.hosts) }
      return tabs
    }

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

        feedback
      }
      .frame(minWidth: 710, idealWidth: 820, maxWidth: 820, minHeight: 510, idealHeight: 550, maxHeight: 550)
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
        pendingHost = nil
        guard let dev else { return }
        if let dpi = dev.hardware.dpi { draftDPI = Double(dpi) }
        if let mode = dev.hardware.smartShiftMode { draftSmartShift = mode }
        if let sens = dev.hardware.smartShiftSensitivity { draftSensitivity = Double(sens) }
      }
      .onChange(of: tab) { _, _ in pendingHost = nil }
      .onChange(of: availableTabs) { _, tabs in
        if !tabs.contains(tab) { tab = .buttons }
      }
    }

    // MARK: - Top Header

    private var headerBar: some View {
      HStack(spacing: 12) {
        HStack(spacing: 8) {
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
          HStack(spacing: 12) {
            Text(dev.connection.rawValue)
            if !dev.awake && !controller.readingDetails {
              Text("移动鼠标唤醒").foregroundStyle(.orange)
                .help("唤醒后若没有自动连接，请刷新设备")
            } else if dev.awake, let battery = dev.batteryPercent {
              Text(dev.charging ? "充电中 \(battery)%" : "电量 \(battery)%")
                .monospacedDigit().foregroundStyle(battery <= 20 ? .orange : Color.studioDetail)
            }
          }.font(.callout).foregroundStyle(Color.studioDetail)
        }

        Spacer()

        Button {
          pendingHost = nil
          Task { await controller.refresh() }
        } label: {
          Label("刷新设备", systemImage: "arrow.clockwise")
        }
        .disabled(controller.busy)

        Button("关闭") { dismiss() }
          .keyboardShortcut(pendingHost == nil ? .cancelAction : nil)
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 14)
      .background(Color.studioPanel.opacity(0.6))
    }

    // MARK: - Left Sidebar

    private var sidebarRail: some View {
      VStack(alignment: .leading, spacing: 6) {
        ForEach(availableTabs) { item in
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
                .font(.callout.weight(.medium))
                .foregroundStyle(selected ? Color.ink : Color.studioDetail)
              Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
              RoundedRectangle(cornerRadius: 10)
                .fill(selected ? Color.studioAccent.opacity(0.14) : Color.clear)
            )
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }

        Spacer()
      }
      .padding(12)
      .frame(width: 154)
      .background(Color.studioPanel.opacity(0.35))
    }

    // MARK: - Main Content

    private var mainStage: some View {
      VStack(alignment: .leading, spacing: 12) {
        statusBanners

        if controller.readingDetails && (controller.selectedDevice == nil || tab != .buttons) {
          ProgressView("正在读取鼠标设置…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if controller.selectedDevice == nil {
          if !controller.needsPermission && controller.conflictApp == nil {
            emptyHardwareNotice(controller.statusMessage.isEmpty ? "连接或唤醒罗技鼠标后，点按「刷新设备」。" : controller.statusMessage)
          }
          Spacer()
        } else {
          switch tab {
          case .buttons:
            ScrollView { buttonsTab }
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
          Text("允许「输入监控」后即可设置鼠标。")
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
          Text("七巧已暂停调整鼠标和接收手势。退出「\(conflict)」后，请刷新设备。")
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
          if controller.readingDetails {
            ProgressView().controlSize(.small)
            Text("正在读取按键…")
          } else {
            Text("中键和侧键设置对所有鼠标生效。")
          }
        }.frame(height: 20).font(.callout).foregroundStyle(Color.studioDetail)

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
        .frame(minHeight: controls.filter(\.onLeft).count > 4 ? 350 : 288)
        .onChange(of: device?.id) { _, _ in
          editingSlot = nil
          hoveredSlot = nil
        }
        if let device, !device.hardware.gamingSlots.isEmpty {
          VStack(alignment:.leading,spacing:8) {
            Text("扩展按键").font(.subheadline.bold())
              .help("七巧会临时接管板载模式，恢复默认动作或退出七巧即可释放")
            Text("扩展按键仅对最后设置的鼠标生效。")
              .font(.caption).foregroundStyle(Color.studioDetail)
            LazyVGrid(columns:[GridItem(.adaptive(minimum:170))]) {
              ForEach(device.hardware.gamingSlots,id: \.self) { key in
                let current = buttonCoordinator.gameAction(key,device:device)
                Menu("按键 \(key + 1)（\(current.title)）") {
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
        return currentAction.title
      }()
      let detail = slot.isWheelSlot ? (wheel.smoothX ? "平滑" : nil) : currentAction.shortcutLabel

      return Button {
        editingSlot = slot
      } label: {
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 4) {
            Text(slot.shortLabel)
              .font(.caption2)
              .foregroundStyle(Color.studioDetail)
            Spacer()
            if let detail { Text(detail).font(.caption).foregroundStyle(Color.studioDetail) }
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
        .background(active ? Color.studioAccent.opacity(0.09) : Color.studioPanel, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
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
          StudioToggleRow("横向滚动反向", isOn: $w.horizontal)
          StudioToggleRow("横向平滑滚动", isOn: $w.smoothX)
        }.panelHint("启用滚轮增强后生效，触控板方向保持不变")
        .padding(14)
        .frame(width: 240)
        .background(Color.cream)
      } else {
        let current = buttonCoordinator.action(for: slot, buttons: wheel.buttons,device:controller.selectedDevice)
        let options = LogiButtonAction.options(for: slot).filter { controller.selectedDevice?.allows($0) ?? !$0.hardwareAction }
        VStack(alignment: .leading, spacing: 6) {
          Text(slot.title).font(.headline)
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
                    if let key = opt.shortcutLabel {
                      Text(key).font(.callout).foregroundStyle(Color.studioDetail)
                    }
                    Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(Color.studioAccent)
                      .opacity(isSelected ? 1 : 0).accessibilityHidden(true)
                  }
                  .padding(.horizontal, 8)
                  .padding(.vertical, 6)
                  .contentShape(Rectangle())
                  .background(
                    RoundedRectangle(cornerRadius: 7)
                      .fill(isSelected ? Color.studioAccent.opacity(0.12) : Color.clear)
                  )
                }
                .buttonStyle(.plain).accessibilityAddTraits(isSelected ? .isSelected : [])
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
                Text("自定义按键规则…")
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
            if device.supportedHIDPP {
              if controller.canRestoreBaseline(for: device.id) {
                Button("恢复之前的设置") {
                  Task { _ = await controller.restoreBaseline(for: device.id) }
                }.disabled(controller.busy || !device.awake || controller.conflictApp != nil)
              }
              if let rate = device.hardware.rate {
                HStack {
                  Text("回报率").font(.subheadline.weight(.semibold))
                    .help("回报率越高，耗电和系统负载越高")
                  Spacer()
                  Menu("\(rate) Hz") {
                    ForEach(device.hardware.rates.keys.sorted(),id: \.self) { hz in
                      Button("\(hz) Hz") { Task { await controller.applyRate(hz,to:device.id) } }
                    }
                  }.fixedSize().disabled(controller.busy || !device.awake || controller.conflictApp != nil)
                }.padding(14).background(Color.studioPanel,in:RoundedRectangle(cornerRadius:12))
              }
              if device.canSetDPI {
                VStack(alignment: .leading, spacing: 10) {
                  HStack {
                    Text("指针灵敏度").font(.subheadline.weight(.semibold))
                      .help("可调范围 \(device.hardware.dpiMin)–\(device.hardware.dpiMax) DPI")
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
                    Button("应用灵敏度") {
                      Task { _ = await controller.applyDPI(Int(draftDPI), to: device.id) }
                    }
                    .disabled(controller.busy || !device.awake || controller.conflictApp != nil)
                  }

                  Divider()
                  HStack(spacing: 8) {
                    Text("按键循环档位").font(.caption).foregroundStyle(Color.studioDetail)
                    Text(buttonCoordinator.profile.dpiPresets.map(String.init).joined(separator: "、") + " DPI")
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
                    Button("重置档位") {
                      buttonCoordinator.updateDPIPresets([1000, 1500, 2400])
                    }
                    .font(.caption)
                  }
                }
                .padding(14)
                .background(Color.studioPanel.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
              }

              if device.hardware.smartShiftMode != nil {
                VStack(alignment: .leading, spacing: 10) {
                  Text("滚轮模式").font(.subheadline.weight(.semibold))
                    .help("控制滚轮的机械阻力。平滑滚动可在鼠标增强里单独设置。")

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
                    .disabled(controller.busy || !device.awake || controller.conflictApp != nil)
                  }
                }
                .padding(14)
                .background(Color.studioPanel.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
              }
            }
          }
        }
      }
    }

    // MARK: - Tab 3: Easy-Switch Hosts & Device Info

    private var hostsTab: some View {
      ScrollView {
        if let device = controller.selectedDevice {
          let paired = device.pairedHosts
          VStack(alignment: .leading, spacing: 18) {
            if !paired.isEmpty {
              VStack(alignment: .leading, spacing: 6) {
                Text("已配对的主机").font(.subheadline.weight(.semibold))
                ForEach(paired) { channel in hostRow(channel, device: device) }
              }
            }
            if device.showsDeviceInfo {
              VStack(alignment: .leading, spacing: 10) {
                Text("设备信息").font(.subheadline.weight(.semibold))
                if let slot = device.slotIndex, (1...6).contains(slot) { infoRow("接收器通道", String(slot)) }
                if let mv = device.hardware.millivolts { infoRow("电池电压", "\(mv) mV") }
                if let dpi = device.hardware.dpi { infoRow("指针灵敏度", "\(dpi) DPI") }
              }.padding(14).background(Color.studioPanel, in: RoundedRectangle(cornerRadius: 12))
            }
          }
        }
      }
    }

    @ViewBuilder private func hostRow(_ channel: LogiHostChannel, device: LogiDevice) -> some View {
      let request = LogiHostSwitch(channel, on: device)
      let blocked = controller.busy || controller.conflictApp != nil || controller.needsPermission
      let title = Text("\(channel.index)  \(channel.name)").lineLimit(1).truncationMode(.middle)
      Group {
        if channel.current {
          HStack {
            title
            Spacer()
            Text("当前主机").foregroundStyle(Color.studioDetail)
          }.padding(.horizontal, 12)
        } else if let request, pendingHost == request {
          HStack(spacing: 10) {
            title
            Spacer()
            Button("取消") { pendingHost = nil }.keyboardShortcut(.cancelAction)
            Button("切换主机") {
              guard pendingHost == request else { return }
              pendingHost = nil
              Task { _ = await controller.switchHost(request) }
            }.buttonStyle(ClayButton(primary: true)).disabled(blocked)
          }.padding(.horizontal, 12)
        } else {
          Button {
            pendingHost = request
          } label: {
            HStack {
              title
              Spacer()
              Text("切换到此主机…").foregroundStyle(Color.studioAccent)
            }.frame(height: 44).padding(.horizontal, 12).contentShape(Rectangle())
          }.buttonStyle(.plain).disabled(blocked || request == nil)
        }
      }.frame(height: 44).background(Color.studioPanel, in: RoundedRectangle(cornerRadius: 8))
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
      HStack {
        Text(label).font(.callout).foregroundStyle(Color.studioDetail)
        Spacer()
        Text(value).font(.callout.weight(.medium))
      }
    }

    private func emptyHardwareNotice(_ text: String) -> some View {
      Text(text).font(.callout).foregroundStyle(Color.studioDetail)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var feedback: some View {
      let message = pendingHost != nil
        ? "切换后此鼠标将断开与本机的连接。按鼠标底部的 Easy-Switch 键可切回。"
        : controller.statusMessage
      let show = pendingHost != nil || (controller.selectedDevice != nil && !controller.needsPermission
        && controller.conflictApp == nil && !controller.readingDetails)
      return Text(show ? message : "").font(.callout)
        .foregroundStyle(pendingHost == nil ? Color.studioDetail : Color.ink)
        .lineLimit(2).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        .padding(.horizontal, 20).padding(.bottom, 6)
    }
  }

#endif
