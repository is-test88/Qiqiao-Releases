import SwiftUI

struct ClipBatchView: View {
  let model: Model
  let rows: ClipRows
  let request: ClipRequest
  let ready: Bool
  let postQueueAction: () -> Void
  let paste: ((Clip) -> Void)?
  let close: () -> Void
  let organized: (([Clip]) -> Void)?
  @State private var batch: ClipBatch
  @State private var cursor: UUID?
  @State private var anchor: UUID?
  private struct Confirmation {
    let batch: ClipBatch
    let revision: Int
  }
  @State private var revision = 0
  @State private var deleting: Confirmation?
  private func invalidateConfirmation() {
    revision &+= 1
    deleting = nil
  }
  @FocusState private var focused: Bool

  init(
    model: Model, rows: ClipRows, request: ClipRequest, ready: Bool,
    initialSelection: ClipBatch = ClipBatch(), anchor: UUID? = nil, end: UUID? = nil, organized: (([Clip]) -> Void)? = nil, paste: ((Clip) -> Void)? = nil,
    queued: (() -> Void)? = nil, close: @escaping () -> Void
  ) {
    self.model = model
    self.rows = rows
    self.request = request
    self.ready = ready
    self.postQueueAction = queued ?? { model.runFromPreferences(.pasteStack) }
    self.paste = paste
    self.close = close
    self.organized = organized
    _batch = State(initialValue: initialSelection)
    _anchor = State(initialValue: anchor)
    _cursor = State(initialValue: end)
  }

  private enum Command {
    case copy(plain: Bool)
    case paste(plain: Bool)
    case enqueue
    case change(ClipBatch.Action)
  }

  private func run(_ command: Command, confirmed: ClipBatch? = nil) {
    guard ready, request.generation == model.historyGeneration else {
      model.say("记录正在更新，请稍后重试")
      return
    }
    do {
      let selected = try (confirmed ?? batch).resolve(in: model.history, visible: rows)
      switch command {
      case .copy(let plain):
        guard model.copyOriginal(try selected.combined(plain: plain)) else { return }
        model.say(plain ? "已按换行合并 \(selected.count) 条" : "已按原格式复制 \(selected.count) 条")
      case .paste(let plain):
        paste?(try selected.combined(plain: plain))
        return
      case .enqueue:
        selected.enqueue(into: &model.queue)
        close()
        postQueueAction()
        return
      case .change(let action):
        var next = model.history
        let count = try selected.apply(action, to: &next)
        if count > 0 {
          let before = organized == nil ? [] : model.history.entries.filter(batch.contains)
          model.history = next
          if case .deleteUnpinned = action { } else { organized?(before) }
        }
        if case .deleteUnpinned = action {
          model.say("已删除 \(count) 条，收藏已保留")
        } else {
          model.say(count == 0 ? "所选记录无需更改" : "已更新 \(count) 条")
        }
      }
      close()
    } catch {
      if error == .stale { batch = ClipBatch() }
      model.say(error.message)
    }
  }

  private func requestDeletion() {
    guard deleting == nil, ready, batch.removable > 0,
      request.generation == model.historyGeneration
    else { return }
    deleting = Confirmation(batch: batch, revision: revision)
  }

  private func handleKey(_ key: KeyPress) -> KeyPress.Result {
    guard ready, !rows.isEmpty, request.generation == model.historyGeneration,
      deleting == nil, NSApp.modalWindow == nil, let window = NSApp.keyWindow,
      window.attachedSheet == nil, window.sheetParent == nil,
      !(window.firstResponder is NSTextView)
    else { return .ignored }
    let modifiers = key.modifiers.intersection([.command, .control, .option, .shift])
    if modifiers == .shift, key.key == .leftArrow || key.key == .rightArrow {
      guard let i = rows.firstIndex(where: { $0.id == cursor }),
        let next = ClipNavigation.index(i, step: key.key == .leftArrow ? -1 : 1, count: rows.count)
      else { return .ignored }
      let start = rows.firstIndex(where: { $0.id == anchor }) ?? i
      anchor = rows[start].id
      cursor = rows[next].id
      batch.selectAll(rows[min(start, next)...max(start, next)])
      return .handled
    }
    anchor = nil
    if key.key == .upArrow || key.key == .downArrow {
      guard modifiers.isEmpty else { return .ignored }
      let i = rows.firstIndex(where: { $0.id == cursor }) ?? 0
      cursor = rows[key.key == .upArrow ? max(0, i - 1) : min(rows.count - 1, i + 1)].id
      return .handled
    }
    guard key.phase == .down else { return .ignored }
    switch key.key {
    case "a" where modifiers == .command:
      batch.selectAll(rows)
    case "c" where modifiers == .command:
      run(.copy(plain: model.alwaysPlain))
    case .return where modifiers.isEmpty || modifiers == .shift:
      let plain = modifiers == .shift || model.alwaysPlain
      run(paste == nil ? .copy(plain: plain) : .paste(plain: plain))
    case .delete, .deleteForward:
      guard modifiers.isEmpty || modifiers == .command else { return .ignored }
      requestDeletion()
    case .space where modifiers.isEmpty:
      let i = rows.firstIndex(where: { $0.id == cursor }) ?? 0
      batch.toggle(rows[i])
    default: return .ignored
    }
    return .handled
  }

  private var tools: some View {
    HStack(spacing: 7) {
      Button("完成", action: close)
      let all = rows.count == batch.count && batch.count > 0
      SelectAllButton(clear: all) {
        if all { batch = ClipBatch() } else { batch.selectAll(rows) }
      }.disabled(!ready || rows.isEmpty)
      Text("已选 \(batch.count) / \(rows.count)").monospacedDigit().font(.callout)
      Spacer(minLength: 0)
      Group {
        Button("加入连续粘贴") { run(.enqueue) }
        Menu("收藏") {
          Button("加星标") { run(.change(.star(true))) }
          Button("取消星标") { run(.change(.star(false))) }
          Button("取消收藏并移出收藏板") { run(.change(.pin(false))) }
          Divider()
          ForEach(model.history.boards) { board in
            Button("移到「\(board.name)」") { run(.change(.move(board.id))) }
          }
          Button("移到未归类收藏") { run(.change(.move(nil))) }
        }.clayMenu().fixedSize()
        Button("删除…", action: requestDeletion).disabled(batch.removable == 0)
          .help("按 ⌫ 确认删除未收藏记录，收藏和原文件会保留")
        Button("合并文本") { run(.copy(plain: true)) }.help("用换行分隔所选文本")
        Button("原格式复制") { run(.copy(plain: false)) }.buttonStyle(ClayButton(primary: true))
      }.disabled(batch.count == 0 || !ready)
    }
  }

  private func row(_ item: Clip) -> some View {
    let checked = batch.contains(item)
    return Button {
      if NSApp.currentEvent?.modifierFlags.contains(.shift) == true,
        let start = rows.firstIndex(where: { $0.id == (anchor ?? cursor) }),
        let end = rows.firstIndex(where: { $0.id == item.id }) {
        anchor = rows[start].id
        batch.selectAll(rows[min(start, end)...max(start, end)])
      } else {
        batch.toggle(item)
        anchor = item.id
      }
      cursor = item.id
      focused = true
    } label: {
      HStack {
        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(checked ? Color.studioAccent : Color.clayDetail)
        Text(item.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        if item.starred { Image(systemName: "star.fill").accessibilityLabel("已加星标") }
        Text(item.source).lineLimit(1).font(.caption).foregroundStyle(Color.clayCaption).frame(
          maxWidth: 100, alignment: .trailing)
      }.clayRow().contentShape(Rectangle())
        .overlay(
          RoundedRectangle(cornerRadius: 12).strokeBorder(
            checked ? Color.studioAccent : cursor == item.id ? Color.ink.opacity(0.55) : .clear,
            lineWidth: 1.4))
    }.buttonStyle(.plain).accessibilityValue(checked ? "已选择" : "未选择")
      .accessibilityAddTraits(checked ? .isSelected : [])
      .id(item.id)
  }

  var body: some View {
    VStack(spacing: 7) {
      tools
      ScrollViewReader { reader in
        ClayScroll {
          LazyVStack { ForEach(rows) { item in row(item) } }
        }.onChange(of: cursor) { _, id in if let id { reader.scrollTo(id) } }
      }
      HStack {
        Text("按列表顺序处理，删除时保留收藏")
        Spacer()
        Text("↑↓ 移动   空格 选择   ⌘A 全选")
        if paste != nil {
          Button(model.alwaysPlain ? "粘贴合并文本 ↩" : "粘贴所选 ↩") { run(.paste(plain: model.alwaysPlain)) }
            .disabled(batch.count == 0 || !ready).help("⇧↩ 合并纯文本\n⌘C 仅复制")
        } else {
          Text(model.alwaysPlain ? "↩ / ⌘C 合并文本" : "↩ / ⌘C 原格式复制   ⇧↩ 合并文本")
        }
      }.font(.caption)
    }.focusable().focused($focused)
      .onAppear {
        focused = true
        #if PREVIEW_FIXTURES
          if CommandLine.arguments.contains("--snapshot")
            && CommandLine.arguments.contains("--paste-batch") && rows.count >= 3
            && batch.count == 0
          {
            batch.toggle(rows[0])
            batch.toggle(rows[2])
          }
        #endif
      }
      .onDisappear { invalidateConfirmation() }
      .onChange(of: request) { old, next in
        invalidateConfirmation()
        if old.text != next.text || old.criteria != next.criteria { close() }
      }
      .onChange(of: ready ? request : nil, initial: true) { _, value in
        guard value != nil else { return }
        if rows.isEmpty {
          close()
          return
        }
        if batch.count > 0, (try? batch.resolve(in: model.history, visible: rows)) == nil {
          batch = ClipBatch()
          model.say("所选记录已变化，请重新选择")
        }
        if !rows.contains(where: { $0.id == cursor }) {
          cursor = batch.count > 0 ? rows.first(where: batch.contains)?.id : rows.first?.id
        }
      }
      .onKeyPress(
        keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .space, .return, .delete, .deleteForward, "a", "c"]
      ) { handleKey($0) }
      .confirmationDialog(
        "删除选中的 \(deleting?.batch.removable ?? 0) 条未收藏记录？收藏和原文件会保留。",
        isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
        titleVisibility: .visible, presenting: deleting
      ) { snapshot in
        Button("删除 \(snapshot.batch.removable) 条", role: .destructive) {
          guard revision == snapshot.revision else { return }
          invalidateConfirmation()
          run(.change(.deleteUnpinned), confirmed: snapshot.batch)
        }
        Button("取消", role: .cancel) {}
      }
  }
}
