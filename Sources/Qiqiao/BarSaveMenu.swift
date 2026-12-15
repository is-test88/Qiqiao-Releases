import SwiftUI

private enum BarSaveAction: String, Identifiable {
  case enable = "在这台 Mac 上自动保存全部分组？"
  case remove = "关闭自动保存并删除本机分组存档？"
  case discard = "删除无法读取的本机分组存档？"
  case reload = "重新载入本机分组？"
  var id: String { rawValue }
  var message: String {
    switch self {
    case .enable:
      "包括始终隐藏组、应用名称、标识、顺序和当前方案。存档和加密密钥保存在本机七巧数据目录。修改立即保存，重开七巧自动恢复。"
    case .remove:
      "当前列表保留到退出，之后的修改不再保存。不会删除你另行导出的文件。"
    case .discard:
      "删除后无法撤销或从这份存档恢复。请先检查是否有备份。"
    case .reload:
      "将替换本次列表并清除撤销记录。未保存的修改会丢失，请先导出需要保留的分组。"
    }
  }
}

struct BarSaveMenu: View {
  let catalog: Catalog
  @State private var action: BarSaveAction?
  private var title: String {
    let state = catalog.barStorage
    if state.busy { return "保存中" }
    switch state.mode {
    case .session: return "分组仅本次有效"
    case .automatic: return "保存中"
    case .failed: return "保存失败"
    case .blocked, .damaged, .conflict: return "保存暂停"
    }
  }
  var body: some View {
    let state = catalog.barStorage
    if state.needsSaveAttention { recoveryMenu }
  }

  private var recoveryMenu: some View {
    let state = catalog.barStorage
    return Menu {
      if !state.error.isEmpty { Text(state.error) }
      switch state.mode {
      case .session:
        Button("开启本机自动保存…") { action = .enable }
      case .automatic: EmptyView()
      case .failed:
        Button("重试保存") { state.save(catalog.barLibrary.layouts) }
        Button("关闭并删除本机存档…", role: .destructive) { action = .remove }
      case .blocked, .damaged, .conflict:
        Button("重新载入…") { action = .reload }
        if state.mode == .damaged {
          Button("删除异常存档…", role: .destructive) { action = .discard }
        }
      }
    } label: {
      Label(title, systemImage: state.error.isEmpty ? "internaldrive" : "exclamationmark.triangle")
    }.clayMenu().fixedSize().disabled(state.busy)
      .help(state.error.isEmpty ? "重新开启分组自动保存" : state.error)
      .confirmationDialog(
        action?.rawValue ?? "本机分组存档",
        isPresented: Binding(
          get: { action != nil }, set: { if !$0 { action = nil } }
        ), titleVisibility: .visible, presenting: action
      ) { choice in
        switch choice {
        case .enable:
          Button("开启自动保存") { state.save(catalog.barLibrary.layouts) }
        case .remove, .discard:
          Button("删除本机存档", role: .destructive) { state.erase() }
        case .reload:
          Button("替换本次列表", role: .destructive) { state.restore(catalog) }
        }
        Button("取消", role: .cancel) {}
      } message: { choice in
        Text(choice.message)
      }
  }
}

struct BarStorageRecovery: View {
  let catalog: Catalog
  var body: some View {
    let state = catalog.barStorage
    VStack(spacing: 12) {
      if state.busy {
        ProgressView().controlSize(.small)
        Text("正在处理本机分组…")
      } else {
        Text(state.error).fontWeight(.medium)
        Text("临时使用不会覆盖存档，原隐藏分组可能作为普通应用显示。").font(.callout)
        HStack {
          Button("重试载入") { state.restore(catalog) }
          Button("仅本次使用") { state.continueTemporarily() }
          if state.mode == .damaged { BarSaveMenu(catalog: catalog) }
        }
      }
    }
  }
}
