import Accessibility
import SwiftUI

struct WheelDeviceEditor: View {
  let wheel: Wheel
  let onClose: () -> Void

  @State private var selected: String?
  @State private var deleting: String?
  @State private var feedback = ""

  private var keys: [String] { wheel.deviceProfiles.keys.sorted() }

  private var current: String? {
    if let selected, wheel.deviceProfiles[selected] != nil { return selected }
    return keys.first
  }

  private var status: String {
    if wheel.enabled { return "请先返回并点「恢复系统滚动」，再编辑设备设置。" }
    if !feedback.isEmpty { return feedback }
    if !wheel.deviceStatus.isEmpty { return wheel.deviceStatus }
    return "点「扫描鼠标」查看已连接的设备。已有设置也可离线编辑。"
  }

  var body: some View {
    VStack(spacing: 10) {
      HStack {
        Label("按鼠标设置滚轮", systemImage: "computermouse").font(.headline)
          .accessibilityAddTraits(.isHeader)
        Spacer()
        Text("设备规则自动保存在这台 Mac 上。").font(.caption)
        Button("完成", action: onClose).keyboardShortcut(.cancelAction).buttonStyle(ClayButton(primary: true))
      }
      VStack(alignment: .leading, spacing: 7) {
        HStack(spacing: 10) {
          Button {
            guard !wheel.enabled else { return }
            feedback = ""
            wheel.scanDevices()
          } label: {
            Label("扫描鼠标", systemImage: "arrow.clockwise")
          }
          deviceMenu
          Spacer()
          Text("只保存设备键和设置，不保存名称。").font(.caption)
        }
        Text(status).lineLimit(2).help(status)
          .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
      }.padding(4).clayRow().disabled(wheel.enabled)
      Group {
        if let key = current {
          editor(key)
        } else {
          VStack(spacing: 9) {
            Image(systemName: "computermouse").font(.system(size: 28))
            Text("为不同鼠标设置方向和手感").font(.headline)
            Text("扫描后从「已连接」中选择一只鼠标。新设置从当前全局设置开始。")
          }.frame(maxWidth: .infinity, maxHeight: .infinity).bed(16)
        }
      }.disabled(wheel.enabled)
      VStack(alignment: .leading, spacing: 3) {
        Label("按型号和连接方式识别。应用规则优先，已识别但未配置的鼠标沿用全局和应用规则。", systemImage: "info.circle")
        Text("无法区分鼠标时使用系统滚动。请逐个试滚，避免同时使用多只鼠标。")
      }.font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(20).frame(width: 600, height: 420)
    .font(.system(size: 13)).foregroundStyle(Color.ink)
    .buttonStyle(ClayButton()).toggleStyle(ClaySwitch())
    .background {
      RoundedRectangle(cornerRadius: 24, style: .continuous)
        .fill(Color.studioPanel)
        .overlay(
          RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(Color.studioLine, lineWidth: 0.5))
    }
    .onExitCommand {
      if deleting != nil { deleting = nil } else { onClose() }
    }
    .onChange(of: status) { _, value in
      AccessibilityNotification.Announcement(value).post()
    }
  }

  private func matches(_ key: String) -> [WheelDevice] {
    wheel.connectedDevices.filter { $0.key == key }
  }

  private func title(_ key: String) -> String {
    let devices = matches(key)
    guard let device = devices.first else { return "离线或未扫描（" + key + "）" }
    if devices.count > 1 { return "同型号多只（" + key + "）" }
    return device.name.isEmpty ? key : device.name + "（" + key + "）"
  }

  private var deviceMenu: some View {
    Menu("已连接 \(wheel.connectedDevices.count) 台") {
      Text("选择鼠标以添加或查看独立设置")
      Divider()
      ForEach(wheel.connectedDevices, id: \.id) { device in
        if let key = device.key, !key.isEmpty {
          let duplicate = matches(key).count > 1
          let exists = wheel.deviceProfiles[key] != nil
          let action = duplicate ? "同型号多只，无法区分" : exists ? "查看设置" : "添加设置"
          Button(action + " " + title(key)) {
            guard !wheel.enabled, matches(key).count == 1, matches(key).first?.id == device.id
            else { return }
            if wheel.deviceProfiles[key] == nil {
              guard wheel.deviceProfiles.count < 32 else {
                feedback = "最多可添加 32 项。请先删除不再使用的设备设置。"
                return
              }
              wheel.deviceProfiles[key] = wheel.profile
              feedback = "已复制当前全局设置，接下来的更改只影响此设备配置。"
            } else {
              feedback = "已选中已有配置，原设置已保留。"
            }
            selected = key
          }.disabled(duplicate)
        } else {
          Text((device.name.isEmpty ? "未知鼠标" : device.name) + "无法识别，保持系统滚动")
        }
      }
    }.clayMenu().fixedSize().disabled(wheel.connectedDevices.isEmpty)
      .accessibilityHint("选择已连接的鼠标，添加或查看它的滚轮设置")
  }

  private func editor(_ key: String) -> some View {
    let profile = Binding<WheelProfile>(
      get: { wheel.deviceProfiles[key] ?? wheel.profile },
      set: { value in
        guard !wheel.enabled, current == key, wheel.deviceProfiles[key] != nil else { return }
        wheel.deviceProfiles[key] = value
        feedback = ""
      })
    return VStack(spacing: 12) {
      HStack(spacing: 10) {
        Text("独立设置（\(keys.count)/32）").fixedSize()
        Menu {
          ForEach(keys, id: \.self) { item in
            Button {
              selected = item
              feedback = ""
            } label: {
              Label(title(item), systemImage: key == item ? "checkmark" : "computermouse")
            }
          }
        } label: {
          Text(title(key)).lineLimit(1).truncationMode(.middle)
        }.clayMenu().panelHint(title(key))
          .accessibilityLabel("编辑设备配置").accessibilityValue(title(key))
        Button("删除…") { deleting = key }.fixedSize()
          .accessibilityLabel("删除设备设置 " + title(key)).panelHint("删除设备设置 " + title(key))
          .confirmationDialog(
            "删除此鼠标的独立设置？",
            isPresented: Binding(
              get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
          ) { target in
            Button("删除设置", role: .destructive) {
              guard !wheel.enabled, current == target else { return }
              wheel.deviceProfiles[target] = nil
              selected = keys.first
              feedback = "已移除设备设置，全局设置和应用规则不变。"
            }
            Button("取消", role: .cancel) {}
          } message: { target in
            Text(verbatim: title(target) + "\n全局设置和应用规则不变。")
          }
      }
      HStack {
        axis("纵向", reverse: profile.vertical, smooth: profile.smoothY)
        Spacer()
        axis("横向", reverse: profile.horizontal, smooth: profile.smoothX)
      }.clayRow()
      HStack(spacing: 12) {
        Text("平滑手感")
        ClaySegments(values: WheelFeel.allCases, selection: profile.feel) { $0.rawValue }
          .accessibilityElement(children: .contain).accessibilityLabel("设备平滑手感")
        WheelTuningMenu(tuning: profile.tuning, feel: profile.feel)
      }
      Text("滚动速度 \(profile.wrappedValue.tuning.gain)%")
        .font(.caption).frame(maxWidth: .infinity, alignment: .leading)
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func axis(_ title: String, reverse: Binding<Bool>, smooth: Binding<Bool>) -> some View {
    HStack(spacing: 10) {
      Text(title).bold()
      Toggle("反向", isOn: reverse).accessibilityLabel(title + "反向")
      Toggle("平滑", isOn: smooth).accessibilityLabel(title + "平滑")
    }
  }
}
