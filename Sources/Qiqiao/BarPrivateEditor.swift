import Accessibility
import SwiftUI

struct BarPrivateEditor: View {
  let divider: BarDivider
  let onClose: () -> Void

  private var mode: DividerMode { divider.privateMode }
  private var ordinary: DividerMode { divider.mode }
  private var warning: String? { divider.privateWarning ?? divider.recovery }

  private var temporary: Bool { divider.showingAllTemporarily }
  private var canReveal: Bool { mode == .collapsed || temporary }

  private var status: String {
    if temporary { return "正在临时显示全部图标。" }
    if ordinary == .off { return "请先回到菜单栏页，添加普通分隔符。" }
    switch mode {
    case .off: return "添加锁，把菜单栏分成三个区域。"
    case .expanded: return "锁已展开。排好图标后，收起最左区。"
    case .collapsed: return "最左区已收起，展开普通区时仍会隐藏。"
    }
  }

  var body: some View {
    VStack(spacing: 8) {
      HStack {
        Label("始终隐藏区", systemImage: "menubar.rectangle").font(.headline)
          .accessibilityAddTraits(.isHeader)
        Spacer()
        Text("仅本次运行有效").font(.caption)
        Button("完成", action: onClose)
      }
      ClayScroll {
        VStack(alignment: .leading, spacing: 9) {
          VStack(alignment: .leading, spacing: 6) {
            Label(status, systemImage: temporary ? "timer" : mode == .collapsed ? "lock.fill" : "lock.open")
              .font(.system(size: 13, weight: .semibold))
            if let recovery = warning {
              Text(recovery).fixedSize(horizontal: false, vertical: true)
            }
            if ordinary != .off {
              HStack(spacing: 10) { controls }
              if canReveal {
                Toggle("⌥ 点击箭头或七巧图标时，也临时显示最左区", isOn: Binding(
                  get: { divider.optionShowsAll }, set: { divider.optionShowsAll = $0 }
                ))
                .toggleStyle(ClaySwitch())
                .accessibilityLabel("按住 Option 点击箭头或七巧图标时，也临时显示最左区")
                .help("默认关闭，仅本次运行有效。关闭时，⌥ 点击只保持普通区展开。")
                Text("临时显示 10 秒后恢复。指针停在图标区、拖动或打开七巧菜单时会推迟。")
                  .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
              }
            }
          }.padding(9).frame(maxWidth: .infinity, alignment: .leading).bed(16)
          VStack(alignment: .leading, spacing: 6) {
            Text("按住 ⌘ 拖动菜单栏图标，按下图从左到右排列。")
              .accessibilityLabel("按住 Command 键，拖动菜单栏图标，从左到右排列。")
            diagram
            Text("收起范围由菜单栏图标的位置决定，与七巧列表的分组和隐藏规则无关。")
              .font(.system(size: 12))
          }
          Label {
            Text("隐藏不能保密。移除锁或退出七巧会释放占位。图标仍不可见时，请检查菜单栏空间。")
              .fixedSize(horizontal: false, vertical: true)
          } icon: {
            Image(systemName: "info.circle").accessibilityHidden(true)
          }.font(.system(size: 12))
        }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
      }
    }
    .padding(20).frame(maxWidth: 588, maxHeight: 372)
    .foregroundStyle(Color.ink).font(.system(size: 13))
    .buttonStyle(ClayButton())
    .background {
      RoundedRectangle(cornerRadius: 24, style: .continuous)
        .fill(Color.studioPanel)
        .overlay(
          RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(Color.studioLine, lineWidth: 0.5))
    }
    .onChange(of: warning ?? status) { _, value in
      AccessibilityNotification.Announcement(value).post()
    }
    .onExitCommand(perform: onClose)
  }

  @ViewBuilder private var controls: some View {
    switch mode {
    case .off:
      Button("添加锁分隔符") { divider.addPrivateDivider() }
        .buttonStyle(ClayButton(primary: true))
        .accessibilityHint("在普通分隔符左侧安排锁，锁左侧的图标可单独收起")
    case .expanded, .collapsed:
      if temporary {
        Button("立即恢复") { divider.restoreTemporary() }
          .buttonStyle(ClayButton(primary: true))
          .accessibilityHint("恢复临时显示前的收起状态")
        Button("保持展开") { divider.showPrivateItems() }
          .accessibilityHint("取消本次自动恢复，最左区和普通区保持展开")
      } else if mode == .expanded {
        Button("收起最左区") { divider.hidePrivateItems() }
          .buttonStyle(ClayButton(primary: true))
          .accessibilityHint("之后展开普通区时，锁左侧的图标仍会隐藏")
      } else {
        Button("临时显示全部") { divider.showAllTemporarily() }
          .buttonStyle(ClayButton(primary: true))
          .accessibilityHint("临时展开最左区和普通区，10 秒后自动恢复，操作七巧菜单时会推迟")
        Button("展开最左区") { divider.showPrivateItems() }
          .accessibilityHint("展开锁左侧的图标，不自动恢复")
      }
      Button("展开并移除锁") { divider.removePrivateDivider() }
        .accessibilityHint("保留普通分隔符，恢复两段布局")
    }
  }

  private var diagram: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 10) {
        zone("始终隐藏区", detail: "单独收起", tint: .purple, hidden: mode == .collapsed)
        marker("锁", image: mode == .collapsed ? "lock.fill" : "lock.open.fill")
        zone("普通收起区", detail: "随箭头收展", tint: .orange, hidden: ordinary == .collapsed)
        marker("箭头", image: "chevron.left")
        zone("常驻区", detail: "保持显示", tint: .green, hidden: false)
        VStack(spacing: 3) {
          Bird().frame(width: 24, height: 24)
          Text("七巧").font(.caption)
        }
      }.fixedSize(horizontal: true, vertical: false)
      Text("始终隐藏区 → 锁 → 普通收起区 → 箭头 → 常驻区 → 七巧")
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity).padding(.vertical, 6).bed(16)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("从左到右依次是始终隐藏区、锁、普通收起区、箭头、常驻区、七巧。锁和箭头分别控制前面的区域。")
  }

  private func marker(_ text: String, image: String) -> some View {
    VStack(spacing: 7) {
      Image(systemName: image).font(.system(size: 15, weight: .bold))
      Text(text).font(.caption)
    }
  }

  private func zone(_ text: String, detail: String, tint: Color, hidden: Bool) -> some View {
    VStack(spacing: 5) {
      Text(text).bold()
      Text(hidden ? "已收起" : detail).font(.caption)
    }
    .frame(width: 98, height: 54)
    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 13))
    .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.clayRim.opacity(0.85)))
    .shadow(color: .shadowClay.opacity(0.12), radius: 2, y: 1)
  }
}
