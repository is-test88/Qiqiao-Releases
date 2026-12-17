import SwiftUI

extension ClipBoard.Tint {
  var color: Color {
    switch self {
    case .orange: .honey
    case .pink: Color(red: 0.92, green: 0.31, blue: 0.46)
    case .blue: Color(red: 0.21, green: 0.5, blue: 0.88)
    case .mint: Color(red: 0.08, green: 0.60, blue: 0.47)
    case .purple: Color(red: 0.60, green: 0.4, blue: 0.84)
    case .yellow: Color(red: 0.94, green: 0.69, blue: 0.1)
    }
  }
}

@MainActor @Observable final class BoardDraft: Identifiable {
  let id = UUID()
  let board: ClipBoard?
  let item: Clip?
  let initialPosition: Int
  var name: String
  var tint: ClipBoard.Tint
  var position: Int

  init(board: ClipBoard? = nil, item: Clip? = nil, position: Int = 0) {
    self.board = board
    self.item = item
    self.name = board?.name ?? ""
    self.tint = board?.tint ?? .orange
    self.position = position
    self.initialPosition = position
  }

  func save(in model: Model) -> String? {
    var next = model.history
    let board = ClipBoard(id: self.board?.id ?? id, name: name, tint: tint)
    guard next.saveBoard(board) else {
      return "请输入不重复的收藏板名，最多 32 个字符"
    }
    if let item {
      guard let current = next.entries.first(where: { $0.id == item.id }),
        current.parts == item.parts, !current.expired(at: .now), next.file(current, in: board.id)
      else {
        return "记录已变化，请返回后重新选择"
      }
    }
    if self.board != nil { next.moveBoard(board.id, to: position) }
    model.history = next
    return nil
  }
}

struct BoardEditor: View {
  let model: Model
  @Bindable var draft: BoardDraft
  let finish: (UUID?) -> Void
  let cancel: () -> Void
  var isCurrent: (() -> Bool)?
  private var current: Bool {
    if let isCurrent { return isCurrent() }
    guard case .board(let active) = model.clipEditor else { return false }
    return active === draft
  }
  @State private var error = ""
  @State private var deleting = false
  @FocusState private var typing: Bool

  func save() {
    guard current else { return }
    if let issue = draft.save(in: model) { error = issue; return }
    finish(draft.board?.id ?? draft.id)
  }
  var body: some View {
    VStack(spacing: 12) {
      HStack {
        Text(draft.board == nil ? "新建收藏板" : "编辑收藏板").font(.headline)
        Spacer()
        Text(model.historyStorage.enabled ? "随剪贴板历史加密保存" : "仅本次使用 · 可在剪贴板页恢复自动保存").font(.caption)
      }
      HStack {
        Image(systemName: "folder.fill").foregroundStyle(draft.tint.color)
        TextField("收藏板名称", text: $draft.name).focused($typing).textFieldStyle(.plain).onSubmit(save)
      }.padding(.horizontal, 12).frame(height: 34).bed(12)
      HStack(spacing: 12) {
        Text("颜色")
        ForEach(ClipBoard.Tint.allCases, id: \.self) { color in
          Button {
            draft.tint = color
          } label: {
            Circle().fill(color.color.gradient).frame(width: 24, height: 24)
              .overlay {
                if draft.tint == color { Image(systemName: "checkmark").bold().foregroundStyle(.white) }
              }
              .shadow(color: color.color.opacity(0.3), radius: 2, y: 2)
          }.buttonStyle(.plain).accessibilityLabel(color.rawValue).accessibilityAddTraits(
            draft.tint == color ? .isSelected : [])
        }
        Spacer()
        if draft.board != nil {
          let i = draft.position
          Text("第 \(i+1) 位")
          Button("前移") { draft.position -= 1 }.disabled(i == 0)
          Button("后移") { draft.position += 1 }.disabled(i + 1 >= model.history.boards.count)
        }
      }
      HStack {
        if let board = draft.board {
          Button("删除板") { deleting = true }
            .confirmationDialog(
              "删除「\(board.name)」？其中的内容会保留在全部收藏。", isPresented: $deleting, titleVisibility: .visible
            ) {
              Button("仅删除收藏板", role: .destructive) {
                guard current else { return }
                model.history.removeBoard(board.id)
                finish(nil)
              }
              Button("取消", role: .cancel) {}
            }
        }
        Text(error).font(.caption)
        Spacer()
        Button("取消", action: cancel)
        Button(draft.item == nil ? "保存" : "新建并收藏", action: save).buttonStyle(
          ClayButton(primary: true))
      }
    }.frame(width: 500).onAppear { typing = true }
  }
}

struct BoardMenu: View {
  let model: Model
  @Binding var criteria: ClipFilter
  @Binding var quickNumbers: Bool
  var body: some View {
    let boards = model.history.boards
    let current = boards.first { $0.id == criteria.boardID }
    Menu {
      Menu(quickNumbers ? "⌘1–9 · 快速粘贴" : "⌘1–9 · 切换收藏板") {
        Picker("⌘1–9 的用途", selection: $quickNumbers) {
          Text("切换收藏板（默认）").tag(false)
          Text("按结果顺序快速粘贴").tag(true)
        }.pickerStyle(.inline)
        Divider()
        Text("快速粘贴按当前结果的前 9 项编号")
        Text("有目标时粘贴，没有目标时复制")
        Text("⇧⌘1–9 使用纯文本")
        Divider()
        Text("⌘← / ⌘→ 切换收藏板 · ⌘0 全部历史")
      }
      Divider()
      Button("全部历史    ⌘0") {
        criteria.boardID = nil
        criteria.pinned = false
      }
      Button("全部收藏") {
        criteria.boardID = nil
        criteria.pinned = true
      }
      Divider()
      ForEach(Array(boards.enumerated()), id: \.element.id) { i, board in
        let shortcut = !quickNumbers && i < 9 ? "    ⌘\(i + 1)" : ""
        Button((current?.id == board.id ? "✓ " : "") + board.name + shortcut) {
          criteria.boardID = board.id
        }
      }
      if !boards.isEmpty {
        Divider()
        Button("上一个收藏板    ⌘←") { criteria.stepBoard(boards, by: -1) }
        Button("下一个收藏板    ⌘→") { criteria.stepBoard(boards, by: 1) }
      }
      Divider()
      Button("新建收藏板…") { model.clipEditor = .board(BoardDraft()) }
      if let current {
        Button("编辑、排序或删除…") {
          guard let index = model.history.boards.firstIndex(of: current) else { return }
          model.clipEditor = .board(BoardDraft(board: current, position: index))
        }
      }
    } label: {
      HStack(spacing: 4) {
        Image(systemName: current == nil ? "folder" : "folder.fill").foregroundStyle(
          current?.tint.color ?? .ink)
        Text(current?.name ?? (criteria.pinned ? "全部收藏" : "收藏板")).lineLimit(1).truncationMode(.tail)
      }
    }.clayMenu().frame(maxWidth: 117)
      .overlay(alignment: .bottom) {
        if let current {
          Capsule().fill(current.tint.color).frame(width: 38, height: 3).padding(.bottom, 1)
            .allowsHitTesting(false)
        }
      }.help((current?.name ?? "选择或新建收藏板") + (quickNumbers ? " · ⌘1–9 快速粘贴" : " · ⌘1–9 切换收藏板"))
      .accessibilityHint("可选择收藏板，或设置 Command 1 至 9 的用途")
  }
}

struct BoardDestinations: View {
  let model: Model
  let item: Clip
  var body: some View {
    ForEach(model.history.boards) { board in
      Button((board.id == item.boardID ? "✓ " : "") + board.name) {
        if !model.history.file(item, in: board.id) { model.say("记录已变化，请重试") }
      }
    }
    if item.boardID != nil {
      Button("移出收藏板并加星标") { model.history.file(item, in: nil) }
    }
    Button("新建收藏板…") { model.clipEditor = .board(BoardDraft(item: item)) }
  }
}
