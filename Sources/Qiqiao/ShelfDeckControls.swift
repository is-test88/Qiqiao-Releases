import SwiftUI

extension ShelfDeck.Page {
  fileprivate var tint: ClipBoard.Tint { ClipBoard.Tint.allCases[color] }
}

struct ShelfPageMenu: View {
  let model: Model
  @Binding var editing: UUID?
  @State private var closing: UUID?

  var body: some View {
    let page = model.deck.current
    let id = page.id
    let closed = model.deck.recentlyClosed
    Menu {
      Button("新建暂存架") { model.changeShelf(id) { try $0.create() } }
        .disabled(model.deck.pages.count >= ShelfDeck.maxPages)
      Button("用剪贴板内容新建架") { model.pasteFiles(to: .new) }
        .disabled(model.deck.pages.count >= ShelfDeck.maxPages || model.shelfArchiveBlocked)
      Button("在桌面悬浮此架") { model.floatShelf(id) }
      #if !QIQIAO_STORE
      if model.cloudSharing.busy || !model.cloudSharing.rows.isEmpty || !model.cloudSharing.status.isEmpty {
        Button(model.cloudSharing.busy ? "查看云分享进度…" : "查看云分享记录…") {
          model.cloudSharing.show(model)
        }
      }
      #endif
      if model.shelfActionRunner.busy {
        Text(model.shelfActionRunner.writing ? "正在写入文件…" : "正在处理即时动作…")
      } else if !model.shelfActionRunner.lastResult.isEmpty {
        Text("上次导出 · " + model.shelfActionRunner.lastResult)
      }
      if let shortcut = model.shelfActionRunner.shortcut {
        Button("忘记快速复制位置「\(shortcut.name)」") {
          model.shelfActionRunner.forgetOutput(shortcut.id)
        }.panelHint("从操作菜单移除 " + shortcut.path + "，保留所有文件")
      }
      Button("即时动作与收藏…") { model.shelfPreferences = .actions }
      Button("自动接收文件…") { model.shelfPreferences = .watch }
      Button("浮窗自动收起…") {
        model.shelfPreferences = .autoHide
      }
      Button("拖动唤出设置…") { model.shelfPreferences = .triggers }
      Button("名称、颜色与视图…") { editing = id }
      Button(page.pinned ? "取消固定" : "固定此架，防止关闭") {
        model.changeShelf(id) {
          try $0.edit(name: page.name, pinned: !page.pinned, list: page.list, color: page.color)
        }
      }
      Divider()
      ForEach(model.deck.pages.sorted { $0.pinned && !$1.pinned }) { item in
        Button {
          if item.id != id { model.changeShelf(id) { try $0.select(item.id) } }
        } label: {
          Label(
            item.name + " · " + String(item.shelf.urls.count),
            systemImage: item.id == id ? "checkmark" : (item.pinned ? "pin.fill" : "folder"))
        }
      }
      Divider()
      if model.deck.canUndo {
        Button("撤销上次跨架操作") {
          if model.changeShelf(id, { try $0.undo() }) { model.say("已还原两个架中的项目") }
        }
      }
      if let latest = closed.first {
        Button("重新打开「\(latest.name)」 · \(latest.count) 项") {
          model.changeShelf(id) { try $0.reopen(latest.id) }
        }.disabled(!model.deck.canReopen)
        if closed.count > 1 {
          Menu("更早关闭的架") {
            ForEach(Array(closed.enumerated().dropFirst()), id: \.element.id) { index, item in
              Button("\(index + 1). \(item.name) · \(item.count) 项") {
                model.changeShelf(id) { try $0.reopen(item.id) }
              }
            }
          }.disabled(!model.deck.canReopen)
        }
      }
      Button("关闭此架…") { closing = id }.disabled(page.pinned)
    } label: {
      Text(page.name).lineLimit(1).truncationMode(.middle)
    }.menuStyle(.borderlessButton).menuIndicator(.visible).tint(Color.ink)
      .font(.system(size: 12, weight: .semibold))
      .padding(.leading, 32).padding(.trailing, 10).frame(maxWidth: 264)
      .frame(height: 34)
      .modifier(ClayPlate())
      .overlay(alignment: .leading) {
        Image(systemName: page.pinned ? "pin.fill" : "folder.fill")
          .foregroundStyle(page.tint.color.gradient).padding(.leading, 10)
          .allowsHitTesting(false).accessibilityHidden(true)
      }
      .accessibilityLabel("当前暂存架，" + page.name + (page.pinned ? "，已固定" : ""))
      .panelHint("切换、新建或设置暂存架 · " + page.name)
      .confirmationDialog(
        "关闭「\(page.name)」？",
        isPresented: Binding(
          get: { closing != nil }, set: { if !$0 { closing = nil } }
        ), titleVisibility: .visible, presenting: closing
      ) { origin in
        Button("关闭此架", role: .destructive) {
          model.closeShelf(origin)
        }
      } message: { _ in
        Text("原文件不变。关闭后不再随暂存架保存，本次运行可找回最近关闭的 5 个架。")
      }
  }
}

struct ShelfPageEditor: View {
  let model: Model
  let origin: UUID
  let finish: () -> Void
  @State private var name: String
  @State private var color: Int
  @State private var view: Int
  @State private var pinned: Bool
  @FocusState private var typing: Bool

  init(model: Model, finish: @escaping () -> Void) {
    self.model = model
    self.finish = finish
    let page = model.deck.current
    origin = page.id
    _name = State(initialValue: page.name)
    _color = State(initialValue: page.color)
    _view = State(initialValue: page.list.map { $0 ? 2 : 1 } ?? 0)
    _pinned = State(initialValue: page.pinned)
  }

  private func apply() {
    if model.changeShelf(
      origin,
      {
        try $0.edit(name: name, pinned: pinned, list: view == 0 ? nil : view == 2, color: color)
      })
    {
      finish()
    }
  }

  var body: some View {
    VStack(spacing: 12) {
      HStack {
        Text("暂存架设置").font(.headline)
        Spacer()
        Text(
          model.shelfStorage.enabled && !model.shelfStorage.locked
            ? "名称和文件位置会加密保存" : "仅本次使用"
        ).font(.caption)
      }
      HStack {
        Image(systemName: "folder.fill").foregroundStyle(ClipBoard.Tint.allCases[color].color)
        TextField("暂存架名称", text: $name).focused($typing).textFieldStyle(.plain).onSubmit(apply)
          .accessibilityLabel("暂存架名称")
      }.padding(.horizontal, 12).frame(height: 34).bed(12)
      HStack(spacing: 12) {
        Text("颜色")
        ForEach(ClipBoard.Tint.allCases.indices, id: \.self) { index in
          let tint = ClipBoard.Tint.allCases[index]
          Button {
            color = index
          } label: {
            Circle().fill(tint.color.gradient).frame(width: 24, height: 24)
              .overlay {
                if color == index { Image(systemName: "checkmark").bold().foregroundStyle(.white) }
              }.shadow(color: tint.color.opacity(0.3), radius: 2, y: 2)
          }.buttonStyle(.plain).accessibilityLabel(tint.rawValue).panelHint(tint.rawValue)
            .accessibilityAddTraits(index == color ? .isSelected : [])
        }
        Spacer()
        ClaySegments(values: [0, 1, 2], selection: $view) { ["跟随默认", "图标", "列表"][$0] }
          .frame(width: 240)
      }
      HStack {
        Toggle("固定此架，防止关闭", isOn: $pinned)
        Spacer()
        Button("取消", action: finish)
        Button("完成", action: apply).buttonStyle(ClayButton(primary: true))
      }
    }.padding(.horizontal, 12).onAppear { typing = true }
  }
}

struct ShelfTransferMenu: View {
  let model: Model
  let origin: UUID
  let urls: Set<URL>
  let finish: () -> Void

  private func transfer(_ target: UUID?, copy: Bool) {
    var name = ""
    var changed = true
    guard
      model.changeShelf(
        origin,
        { deck in
          let id: UUID
          if let target {
            id = target
          } else {
            try deck.create()
            id = deck.selected
            try deck.select(origin)
          }
          let before = deck.pages.first { $0.id == id }?.shelf
          try deck.transfer(urls, to: id, copy: copy)
          guard let destination = deck.pages.first(where: { $0.id == id }) else { return }
          if let before, copy {
            changed =
              before.urls != destination.shelf.urls || before.missing != destination.shelf.missing
              || before.accesses.count != destination.shelf.accesses.count
          }
          name = destination.name
          if target == nil { try deck.select(id) }
        })
    else { return }
    if changed { finish() }
    model.say(changed ? (copy ? "已复制到" : "已移到") + "「\(name)」" : "目标架已有这些项目")
  }

  var body: some View {
    ForEach([false, true], id: \.self) { copy in
      Menu((copy ? "复制引用到" : "移到") + "其他架 · \(urls.count) 项") {
        Text("仅调整暂存架，原文件不变")
        Button("新建暂存架") { transfer(nil, copy: copy) }
          .disabled(model.deck.pages.count >= ShelfDeck.maxPages)
        ForEach(model.deck.pages.filter { $0.id != origin }) { page in
          Button(page.name) { transfer(page.id, copy: copy) }
        }
      }.disabled(urls.isEmpty)
    }
  }
}
