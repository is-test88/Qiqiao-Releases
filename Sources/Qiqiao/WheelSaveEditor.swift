import SwiftUI

struct WheelSaveEditor: View {
  let count: Int
  let devices: Int
  let saved: Bool
  let dirty: Bool
  let damaged: Bool
  let resumeOnLaunch: Bool
  let message: String
  let onSave: () -> Void
  let onRestore: () -> Void
  let onReset: () -> Void
  let onClose: () -> Void

  @State private var confirming = false

  private var status: String {
    if damaged { return "保存的设置无法读取" }
    if dirty { return "有未保存的更改" }
    return saved ? "已保存到本机" : "使用默认参数"
  }

  private var resetWarning: String {
    "停止鼠标增强，清除已保存的设置和全部应用和设备规则。此操作无法撤销。"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label("鼠标设置与应用规则", systemImage: "computermouse").font(.headline)
          .accessibilityAddTraits(.isHeader)
        Spacer()
        Text("应用 \(count) · 设备 \(devices)").font(.system(size: 12)).monospacedDigit()
        Button("关闭", action: onClose).buttonStyle(ClayButton())
      }
      HStack(spacing: 12) {
        Image(systemName: damaged ? "exclamationmark.triangle.fill" : "internaldrive.fill")
          .font(.system(size: 22)).foregroundStyle(Color(red: 0.65, green: 0.28, blue: 0.07))
          .accessibilityHidden(true)
        copy(
          status,
          damaged
            ? "已暂停保存和恢复。可关闭面板保留原记录，或恢复默认设置。"
            : resumeOnLaunch ? "七巧启动时会自动开启已保存的滚轮设置。"
            : "设置自动保存在本机。")
      }.padding(.horizontal, 13).frame(height: 60).bed(14)
      if dirty && !damaged {
        HStack {
          copy("保存到本机", "保存滚轮、快捷键、应用和设备规则。设备仅记型号标识和连接方式。")
          Button("保存当前设置", action: onSave).buttonStyle(ClayButton(primary: true))
            .disabled(damaged || confirming || (saved && !dirty))
            .accessibilityHint("将当前设置写入本机，替换上次保存的版本")
        }.padding(.horizontal, 4).frame(height: 60).clayRow()
        HStack {
          copy("恢复上次保存", "停止增强并恢复已保存的设置和规则。未保存的更改会丢失。")
          Button("恢复上次保存", action: onRestore).buttonStyle(ClayButton())
            .disabled(damaged || confirming || !saved)
            .accessibilityHint("停止增强并覆盖当前未保存的更改")
        }.padding(.horizontal, 4).frame(height: 60).clayRow()
      }
      HStack(spacing: 8) {
        copy(confirming ? "确认清除设置和规则？" : "恢复默认设置", resetWarning)
        if confirming {
          Button("确认清除", role: .destructive) {
            confirming = false
            onReset()
          }.buttonStyle(ClayButton()).accessibilityHint(resetWarning)
          Button("取消") { confirming = false }.buttonStyle(ClayButton(primary: true))
        } else {
          Button("恢复默认…") { confirming = true }.buttonStyle(ClayButton())
            .accessibilityHint("需要再次确认。\(resetWarning)")
        }
      }.padding(.horizontal, 4).frame(height: 60).clayRow()
      Text(message.isEmpty ? (damaged ? "关闭面板不会清除已保存的记录。" : "滚轮设置自动保存，临时试滚除外。") : message)
        .font(.system(size: 12)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
        .help(message)
    }
    .padding(20).frame(width: 600, height: dirty && !damaged ? 420 : 280)
    .foregroundStyle(Color.ink)
    .background {
      RoundedRectangle(cornerRadius: 24, style: .continuous)
        .fill(Color.studioPanel)
        .overlay(
          RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(Color.studioLine, lineWidth: 0.5))
    }
    .onExitCommand {
      if confirming { confirming = false } else { onClose() }
    }
    .onChange(of: confirming) { _, value in
      if value { AccessibilityNotification.Announcement("请确认恢复默认设置。\(resetWarning)").post() }
    }
    .onChange(of: message) { _, value in
      if !value.isEmpty { AccessibilityNotification.Announcement(value).post() }
    }
  }

  private func copy(_ title: String, _ detail: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.system(size: 13, weight: .semibold))
      Text(detail).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
    }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
  }
}
