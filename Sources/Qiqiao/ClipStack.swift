import SwiftUI

// Leave ordinary ⌘C / ⌘V with the source application. Only accepted history entries can join.
@MainActor final class ClipStack {
  private let progress = QueueProgress()
  private var panel: Popup?
  private var escapeMonitor: Any?
  private weak var owner: Model?

  func focusCards() { panel?.makeKeyAndOrderFront(nil) }

  func dismiss() {
    if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor); self.escapeMonitor = nil }
    progress.stop()
    owner?.collectingCopies = false
    owner = nil
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
  }

  func advance(_ model: Model) {
    guard PasteTarget.sessionActive else { return }
    if panel == nil { toggle(model, adding: nil) }
    model.collectingCopies = false
    guard !model.queue.ids.isEmpty else { model.say("队列中没有待粘贴项目"); return }
    if model.queue.prepared != nil {
      guard model.queue.confirm(current: NSPasteboard.general.changeCount) else {
        model.say("剪贴板已变化，队列已保留。再按一次重新复制")
        return
      }
      if model.queue.ids.isEmpty { model.say("已确认最后一项，可撤销出队"); return }
    }
    model.nextCopy()
  }

  func toggle(_ model: Model, adding clip: Clip?, collect: Bool = true) {
    if panel != nil && clip == nil { dismiss(); return }
    if let clip { model.queue.enqueue(clip.id) }
    if panel != nil { panel?.orderFrontRegardless(); return }
    let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    guard let frame = screen?.visibleFrame else { return }
    owner = model
    model.collectingCopies = collect && model.recording && clip == nil
    let size = CGSize(width: frame.width - 16, height: min(StackContent.panelHeight, frame.height - 16))
    let window = Popup(contentRect: CGRect(origin: .zero, size: size),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    window.setFrameOrigin(CGPoint(x: frame.minX + 8, y: frame.minY + 8))
    window.level = .floating
    window.hidesOnDeactivate = false
    window.isReleasedWhenClosed = false
    window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    window.isOpaque = false
    window.backgroundColor = .clear
    window.sharingType = .none
    let close = { [weak self] in self?.dismiss() }
    window.dismissAction = { close() }
    window.contentView = NSHostingView(rootView: StackContent(model: model, progress: progress) { close() }.frame(width: size.width, height: size.height))
    panel = window
    window.orderFrontRegardless()
    // Observe only while the queue is open. Never steal typing or request access.
    if AXIsProcessTrusted() {
      escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
        guard event.keyCode == 53, !event.isARepeat,
          event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
          let self, let window, self.panel === window, window.isOnActiveSpace else { return }
        self.dismiss()
      }
    }
  }
}

struct StackContent: View {
  static let panelHeight: CGFloat = 286
  enum Scope: Hashable { case queue, history, starred, board(UUID) }
  let model: Model
  let progress: QueueProgress
  let close: () -> Void
  @State private var scope: Scope
  @State private var index = 0
  @State private var preview: ClipVersion?
  @FocusState private var focused: Bool

  init(model: Model, progress: QueueProgress, close: @escaping () -> Void) {
    self.model = model
    self.progress = progress
    self.close = close
    _scope = State(initialValue: model.queue.ids.isEmpty && !model.collectingCopies ? .history : .queue)
  }

  private func tab(_ title: String, _ icon: String, _ value: Scope, tint: Color = .studioAccent) -> some View {
    Button {
      scope = value
      index = 0
    } label: {
      Label(title, systemImage: icon).lineLimit(1).padding(.horizontal, 11).frame(height: 30)
        .background(scope == value ? tint.opacity(0.10) : .clear, in: Capsule())
        .overlay(Capsule().strokeBorder(scope == value ? tint : .clear))
    }.accessibilityAddTraits(scope == value ? .isSelected : []).help(title)
  }

  private func header(_ queue: PasteQueue) -> some View {
    HStack(spacing: 8) {
      tab("粘贴队列  \(queue.ids.count)", "square.stack", .queue)
      Divider().frame(height: 18)
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 4) {
          tab("历史", "clock", .history)
          tab("星标", "star.fill", .starred)
          ForEach(model.history.boards) { board in
            tab(board.name, "circle.fill", .board(board.id), tint: board.tint.color)
          }
        }
      }
      Button {
        if !model.recording { model.setRecording(true) }
        model.collectingCopies = model.recording && !model.collectingCopies
        if model.collectingCopies { scope = .queue; index = 0 }
      } label: {
        Label(model.collectingCopies ? "收集中" : model.recording ? "收集复制" : "开启记录并收集",
          systemImage: model.collectingCopies ? "pause.circle.fill" : "plus.circle")
          .foregroundStyle(model.collectingCopies ? Color.green : .ink)
      }.panelHint(model.collectingCopies ? "暂停收集" : "将新复制的内容依次加入队列")
      if !queue.ids.isEmpty { PasteQueueMenu(model: model) }
      Button { model.queue.undo() } label: { Image(systemName: "arrow.uturn.backward") }
        .disabled(queue.completed.isEmpty).panelHint("撤销出队").accessibilityLabel("撤销出队")
      Menu {
        Button("结束并清空队列", role: .destructive) { close(); model.queue = PasteQueue() }
          .disabled(queue.ids.isEmpty && queue.completed.isEmpty)
      } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton)
        .fixedSize().accessibilityLabel("更多队列操作").panelHint("更多队列操作")
      PanelIcon(title: "收起并保留队列 Esc", symbol: "xmark", action: close)
    }.font(.system(size: 13, weight: .medium)).lineLimit(1)
  }

  private func items(_ queue: PasteQueue) -> [Clip] {
    let entries = model.history.entries
    switch scope {
    case .starred: return entries.filter(\.starred)
    case .history: return entries
    case .board(let id): return entries.filter { $0.boardID == id }
    case .queue:
      let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      return queue.ids.compactMap { byID[$0] }
    }
  }

  private func pick(_ item: Clip, at position: Int, queue: PasteQueue) {
    guard !model.historyStorage.restoring, !model.clipMigration.busy,
      model.history.entries.contains(where: ClipVersion(item).matches), !item.expired(at: Date())
    else { model.say("记录已变化，请重新选择"); return }
    focused = true
    index = position
    if scope == .queue {
      guard model.queue.revision == queue.revision, queue.ids.indices.contains(position),
        queue.ids[position] == item.id else { return }
      model.collectingCopies = false
      if position == 0 { model.nextCopy() } else { _ = model.copyForPaste(item) }
    } else {
      model.queue.enqueue(item.id)
    }
  }

  private func organize(_ item: Clip, _ action: ClipBatch.Action) {
    guard !model.historyStorage.restoring, !model.historyStorage.locked, !model.clipMigration.busy
    else { model.say("暂时无法修改，请检查历史存档"); return }
    var batch = ClipBatch()
    batch.toggle(item)
    do {
      let selected = try batch.resolve(in: model.history, visible: model.history.entries)
      var next = model.history
      if try selected.apply(action, to: &next) > 0 { model.history = next }
    } catch ClipBatch.Failure.expiredFavorite {
      model.say("此项已过期，请在历史中确认取消固定")
    } catch { model.say("记录或分组已变化，请重新选择") }
  }

  private func card(_ item: Clip, _ i: Int, _ queue: PasteQueue) -> some View {
    let kind = ClipCard.Kind(item)
    let badge = kind.badge
    let queued = scope == .queue
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    return VStack(spacing: 0) {
      HStack(spacing: 6) {
        Image(systemName: badge.icon).foregroundStyle(badge.tint)
        Text(queued ? "\(i + 1) · \(badge.title)" : badge.title).monospacedDigit()
        Spacer()
        Button { organize(item, .star(!item.starred)) } label: {
          Image(systemName: item.starred ? "star.fill" : "star")
            .foregroundStyle(item.starred ? Color.honey : .clayCaption).frame(width: 24, height: 24)
        }.panelHint(item.starred ? "取消星标" : "加星标").accessibilityLabel(item.starred ? "取消星标" : "加星标")
        if queued {
          Button {
            guard model.queue.revision == queue.revision, queue.ids.indices.contains(i),
              queue.ids[i] == item.id else { return }
            model.queue.remove(at: i)
          } label: { Image(systemName: "minus.circle").frame(width: 24, height: 24) }
            .panelHint("移出队列").accessibilityLabel("移出第 \(i + 1) 项")
        } else {
          Button { pick(item, at: i, queue: queue) } label: {
            if let number = queue.ids.firstIndex(of: item.id) {
              Text("#\(number + 1)").monospacedDigit().frame(minWidth: 24, minHeight: 24)
            } else { Image(systemName: "plus.circle").frame(width: 24, height: 24) }
          }.panelHint("加入粘贴队列，可重复").accessibilityLabel("加入粘贴队列")
        }
      }.font(.system(size: 12, weight: .semibold)).padding(.horizontal, 12)
        .frame(height: 34).overlay(alignment: .bottom) { Divider() }
      Button { pick(item, at: i, queue: queue) } label: {
        VStack(alignment: .leading, spacing: 7) {
          Group {
            switch kind {
            case .image: ClipThumbnail(item: item, pixels: 360)
            case .color(let color, _): ClipColorSwatch(color: color)
            default: Text(verbatim: String(item.title.prefix(260))).lineLimit(5).multilineTextAlignment(.leading)
            }
          }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
          Text(verbatim: item.cardName).lineLimit(2).truncationMode(.middle)
            .font(.system(size: 13, weight: .semibold)).multilineTextAlignment(.leading)
            .frame(height: 34).frame(maxWidth: .infinity, alignment: .leading)
            .help(item.cardName + " · " + item.source + " · " + item.created.formatted())
        }.padding(.horizontal, 12).padding(.vertical, 8).contentShape(Rectangle())
      }.contextMenu {
        Button("预览") { preview = ClipVersion(item) }
        Button(item.starred ? "取消星标" : "加星标") { organize(item, .star(!item.starred)) }
        ForEach(model.history.boards) { board in
          Button("移到「" + board.name + "」") { organize(item, .move(board.id)) }
        }
        if item.boardID != nil {
          Button("移出分组并加星标") { organize(item, .move(nil)) }
        }
      }.help(queued ? (i == 0 ? "复制下一条" : "单独复制，保留队列顺序") : "加入粘贴队列")
    }.frame(width: 208, height: 152).background(Color.studioPanel).clipShape(shape)
      .overlay(shape.strokeBorder(i == index ? Color.studioAccent : Color.studioLine, lineWidth: i == index ? 2 : 1))
  }

  var body: some View {
    let queue = model.queue
    let rows = items(queue)
    VStack(spacing: 9) {
      header(queue).frame(height: 30)
      if let preview, let item = rows.first(where: preview.matches) {
        ClipPreviewView(item: item, close: { self.preview = nil }, copy: {
          guard model.history.entries.contains(where: preview.matches) else { return }
          model.collectingCopies = false
          _ = model.copyForPaste(item)
        }, paste: nil)
      } else if rows.isEmpty {
        HStack {
          if scope == .history && !model.recording && !model.historyStorage.restoring {
            Text("记录已关闭 · 点右上角「开启记录并收集」从下一次复制开始")
          } else if model.collectingCopies && scope == .queue {
            Text("回到原应用按 ⌘C，新复制的内容会依次加入这里")
          } else if scope == .queue {
            Text(queue.completed.isEmpty ? "队列为空" : "已全部完成")
            Button("从历史添加") { scope = .history; index = 0 }.buttonStyle(PanelAction())
          } else {
            Text(scope == .history ? "暂无记录" : "此分组暂无内容")
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollViewReader { reader in
          ClayScroll(.horizontal) {
            LazyHStack(spacing: 12) {
              ForEach(rows.indices, id: \.self) { i in card(rows[i], i, queue).id(i) }
            }
          }.id(scope)
            .onChange(of: index) { _, i in reader.scrollTo(i) }
            .onChange(of: queue.ids.first) { _, _ in
              if scope == .queue { index = 0; reader.scrollTo(0) }
            }
        }
      }
      HStack {
        Text(model.note.isEmpty ? (scope == .queue ? "点按复制" : "点按加入队列") : model.note)
          .foregroundStyle(Color.secondary).lineLimit(1)
        Spacer()
        if let key = model.shortcut.bindings[.advanceStack] { Text(key.label).foregroundStyle(Color.secondary) }
        if !AppEnvironment.sandboxed {
          Button(progress.active ? "停止连续粘贴" : "连续粘贴 ⌘V") {
            if progress.active { progress.stop(); model.say("已停止，队列保留") }
            else if model.queue.revision == queue.revision { progress.start(model) }
          }.buttonStyle(PanelAction()).disabled(!progress.active && queue.ids.isEmpty)
            .help("复制队首，在其他应用按 ⌘V 后准备下一条。按键不代表接收成功，关闭队列自动停止")
        }
        Button("复制下一条") {
          progress.stop()
          guard queue.revision == model.queue.revision else { return }
          model.collectingCopies = false
          model.nextCopy()
        }.disabled(queue.ids.isEmpty).buttonStyle(PanelAction())
        Button("确认已粘贴") {
          if queue.revision == model.queue.revision { model.confirmNextPaste() }
        }.disabled(queue.prepared == nil).buttonStyle(PanelAction(primary: true))
      }.font(.callout)
    }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
      .studioGlass(20).panelHintLayer()
      .foregroundStyle(Color.primary).buttonStyle(.plain)
      .focusable().focusEffectDisabled().focused($focused)
      .onAppear { focused = true }
      .onDisappear { progress.stop() }
      .onChange(of: queue.revision) { progress.reconcile(model) }
      .onChange(of: queue.prepared) { progress.reconcile(model) }
      .onChange(of: model.collectingCopies) { progress.reconcile(model) }
      .onChange(of: scope) { preview = nil }
      .onChange(of: model.historyGeneration) {
        if let preview, !rows.contains(where: preview.matches) { self.preview = nil }
      }
      .onKeyPress(.space) {
        guard rows.indices.contains(index) else { return .ignored }
        preview = preview == nil ? ClipVersion(rows[index]) : nil
        return .handled
      }
      .onKeyPress(.return) {
        guard preview == nil else { return .handled }
        guard rows.indices.contains(index) else { return .ignored }
        pick(rows[index], at: index, queue: queue)
        return .handled
      }
      .onMoveCommand { direction in
        guard preview == nil, !rows.isEmpty else { return }
        if direction == .left { index = max(0, index - 1) }
        if direction == .right { index = min(rows.count - 1, index + 1) }
      }
      .onChange(of: rows.count) { _, count in index = min(index, max(0, count - 1)) }
      .onExitCommand { if preview != nil { preview = nil } else { close() } }
  }
}
