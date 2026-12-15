import SwiftUI

struct BarCollectEditor: View {
  let plan: BarCollectPlan
  let onConfirm: () -> Void
  let onCancel: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label("批量移入「收起」组", systemImage: "folder.badge.plus")
          .font(.headline).accessibilityAddTraits(.isHeader)
        Spacer()
        Label(plan.saved ? "已开启本机自动保存" : "未开启自动保存",
              systemImage: plan.saved ? "internaldrive.fill" : "clock")
          .font(.caption).foregroundStyle(Color.clayDetail)
      }
      VStack(alignment: .leading, spacing: 5) {
        Text("仅将尚未设置规则的新图标移到「收起」组，不受搜索条件限制。")
          .fontWeight(.semibold)
        Text("离线应用和「始终隐藏」组保持不变。同一应用的多个图标一起分组。")
      }
      .fixedSize(horizontal: false, vertical: true)
      HStack {
        Text("将移动 \(plan.rows.count) 个应用").fontWeight(.semibold)
        Spacer()
        Text("已识别 \(plan.iconCount) 个菜单栏图标")
          .font(.caption).foregroundStyle(Color.clayDetail)
      }.monospacedDigit()
      preview
      Label {
        Text("已明确设为「始终显示」的应用保持不变。")
          .fixedSize(horizontal: false, vertical: true)
      } icon: {
        Image(systemName: "info.circle").accessibilityHidden(true)
      }.font(.system(size: 12))
      HStack(spacing: 10) {
        Text("可在「分组」菜单中选「撤销上次修改」。")
          .font(.system(size: 12))
        Spacer()
        Button("取消", action: onCancel).keyboardShortcut(.cancelAction)
        Button("移入 \(plan.rows.count) 个应用", action: onConfirm)
          .buttonStyle(ClayButton(primary: true))
          .disabled(plan.rows.isEmpty)
          .accessibilityHint("移入七巧列表的收起组，系统菜单栏位置不变")
      }
    }
    .padding(20).frame(width: 616, height: 388)
    .foregroundStyle(Color.ink).font(.system(size: 13))
    .buttonStyle(ClayButton())
    .background {
      RoundedRectangle(cornerRadius: 24, style: .continuous)
        .fill(Color.studioPanel)
        .overlay(
          RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(Color.studioLine, lineWidth: 0.5))
    }
  }

  @ViewBuilder private var preview: some View {
    if plan.rows.isEmpty {
      Text("暂无可移动的新图标")
        .frame(maxWidth: .infinity, maxHeight: .infinity).bed(16)
    } else {
      ClayScroll {
        LazyVStack(spacing: 4) {
          ForEach(plan.rows) { row in
            HStack(spacing: 10) {
              Text(row.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                .frame(width: 200, alignment: .leading)
              Text(row.bundle).font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Color.clayDetail).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 20).clayRow()
            .help(row.name + "\n" + row.bundle)
            .accessibilityElement(children: .combine)
          }
        }.padding(3)
      }.padding(6).bed(16)
    }
  }
}
