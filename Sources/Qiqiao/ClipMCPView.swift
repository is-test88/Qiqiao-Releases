import SwiftUI

struct ClipMCPView: View {
  let model: Model
  let flow: ClipMCP
  let close: () -> Void
  @State private var showCommand = false

  private var session: Bool { flow.listening || flow.connected }

  var body: some View {
    VStack(spacing: 7) {
      if let request = flow.request {
        review(request).id(request.id)
      } else if session {
        connection
      } else {
        ClipMCPSelection(model: model, flow: flow, close: close)
      }
    }
    .frame(maxWidth: 650, maxHeight: 180)
    .font(.system(size: 12)).foregroundStyle(Color.ink).buttonStyle(ClayButton())
    .onExitCommand {
      if let request = flow.request { flow.answer(request.id, allow: false) } else { close() }
    }
    .onChange(of: flow.request?.id) { _, id in
      showCommand = false
      if id != nil { AccessibilityNotification.Announcement("本机客户端请求读取剪贴板，请核对原文。按 Esc 拒绝。").post() }
    }
    .onChange(of: session) { _, _ in showCommand = false }
    .onChange(of: flow.message) { _, message in
      if !message.isEmpty { AccessibilityNotification.Announcement(message).post() }
    }
  }

  private var disconnect: some View {
    Button("断开并撤销", role: .destructive) { flow.stop() }
      .fixedSize().accessibilityHint("立即结束连接，已交给客户端的内容无法收回")
      .help("立即停止后续读取，已交给客户端的内容无法收回")
  }

  @ViewBuilder private var connection: some View {
    HStack {
      Button(action: close) { Label("返回", systemImage: "chevron.left") }
        .accessibilityHint("保持本次连接")
      Label(flow.connected ? "本机客户端已连接" : "等待本机客户端连接", systemImage: "link")
        .font(.headline).accessibilityAddTraits(.isHeader)
      Spacer()
      Text("返回后保持连接 · 最长 10 分钟").font(.caption)
      disconnect
    }
    ClayScroll {
      VStack(alignment: .leading, spacing: 6) {
        if !flow.connected {
          HStack {
            Text("仅将命令交给你信任的本机 MCP 客户端。")
            Spacer()
            Button(showCommand ? "隐藏命令" : "查看命令") { showCommand.toggle() }
            Button("复制本机命令") { flow.copyCommand() }.buttonStyle(ClayButton(primary: true))
          }.clayRow()
          if showCommand {
            Text(verbatim: flow.command).font(.system(size: 11, design: .monospaced))
              .fixedSize(horizontal: false, vertical: true)
              .frame(maxWidth: .infinity, alignment: .leading).padding(8).bed(10)
          }
        } else {
          Label("连接不代表已授权。每次查询都需要你核对并允许。", systemImage: "hand.raised")
            .frame(maxWidth: .infinity, alignment: .leading).padding(10).bed(12)
        }
        Text("无法验证客户端身份。获准的文本可能被转发，断开后也无法收回。")
          .fixedSize(horizontal: false, vertical: true)
      }.padding(4)
    }
    status("授权仅本次有效，不写入磁盘。")
  }

  @ViewBuilder private func review(_ request: ClipMCP.Request) -> some View {
    HStack {
      Label("核对读取请求", systemImage: "hand.raised").font(.headline)
        .accessibilityAddTraits(.isHeader)
      Text("客户端身份未验证，内容可能外传。")
      Spacer()
      disconnect
    }
    ClayScroll {
      VStack(alignment: .leading, spacing: 6) {
        Text("查询关键词").font(.caption.bold()).accessibilityAddTraits(.isHeader)
        Text(verbatim: request.query).fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading).clayRow()
        if request.texts.isEmpty {
          Text("没有匹配的记录。允许后只返回空结果。")
        }
        ForEach(request.texts.indices, id: \.self) { index in
          Text("将发送的原文 · \(index + 1) / \(request.texts.count)").font(.caption.bold())
            .accessibilityAddTraits(.isHeader)
          Text(verbatim: request.texts[index]).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(8).bed(10)
        }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
    }
    HStack {
      Text("共 \(request.texts.count) 条 · 滚动核对全文，发送后无法收回。")
      Spacer()
      Button("拒绝") { flow.answer(request.id, allow: false) }
        .buttonStyle(ClayButton(primary: true)).help("拒绝本次查询（Esc）")
      Button("仅允许本次") { flow.answer(request.id, allow: true) }
        .accessibilityHint("只回复这次查询，共 \(request.texts.count) 条匹配原文")
    }.layoutPriority(1)
  }

  private func status(_ fallback: String) -> some View {
    let text = flow.message.isEmpty ? fallback : flow.message
    return Text(text).lineLimit(2).help(text).frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct ClipMCPSelection: View {
  let model: Model
  let flow: ClipMCP
  let close: () -> Void
  @State private var selected = Set<UUID>()
  @State private var expanded: UUID?
  @State private var board: UUID?
  @State private var selectedOnly = false
  @State private var entries: [Clip] = []
  @State private var revision: Int?
  @State private var changed = false

  private var ready: Bool { revision == model.historyGeneration }
  private var visible: [Clip] {
    if selectedOnly { return entries.filter { selected.contains($0.id) } }
    guard let board else { return entries }
    return entries.filter { $0.boardID == board }
  }

  var body: some View {
    let generation = model.historyGeneration
    VStack(spacing: 7) {
      HStack(spacing: 8) {
        Button(action: close) { Label("返回", systemImage: "chevron.left") }
        Label("本机 MCP · 未连接", systemImage: "link").font(.headline)
          .accessibilityAddTraits(.isHeader)
        Spacer()
        scope
        Button(selectedOnly ? "返回候选" : "核对已选 \(selected.count)/50") {
          selectedOnly.toggle()
          expanded = nil
        }.fixedSize().disabled(!ready || (selected.isEmpty && !selectedOnly))
      }
      if ready {
        let rows = visible
        ClayScroll {
          if rows.isEmpty {
            Text(selectedOnly ? "尚未选中记录" : "此范围没有可选的纯文本，每条最多 4096 字节。")
              .frame(maxWidth: .infinity, alignment: .leading).padding(12)
          } else {
            LazyVStack(spacing: 5) {
              ForEach(rows) { item in row(item) }
            }.padding(4)
          }
        }.id(Filter(board: board, selectedOnly: selectedOnly))
      } else {
        ProgressView("正在筛选可用纯文本…").controlSize(.small)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text("仅查询手选纯文本，每次须批准。客户端身份未验证，内容可能外传。")
          Text(
            changed
              ? "部分记录已变化，请重新核对已选内容。"
              : flow.message.isEmpty ? "断开即撤销，授权不保存。切换收藏板会保留已选项。" : flow.message
          )
          .lineLimit(1).help(flow.message)
        }
        Spacer(minLength: 0)
        Button("开启 10 分钟连接") {
          guard ready, !selected.isEmpty else { return }
          flow.start(model, ids: selected)
        }.buttonStyle(ClayButton(primary: true)).fixedSize().disabled(!ready || selected.isEmpty)
          .accessibilityHint("允许客户端请求查询已选的 \(selected.count) 条记录，每次仍需你确认")
      }.layoutPriority(1)
    }
    .task(id: generation) {
      guard let next = await Self.candidates(model.history.entries),
        !Task.isCancelled, generation == model.historyGeneration
      else { return }
      // Keep a selection across unrelated copies only if the reviewed bytes still match.
      let previous = Dictionary(
        entries.filter { selected.contains($0.id) }.map { ($0.id, $0) },
        uniquingKeysWith: { first, _ in first })
      let kept = Set(
        next.compactMap { clip -> UUID? in
          guard let old = previous[clip.id], old.created == clip.created,
            old.parts == clip.parts, old.boardID == clip.boardID
          else { return nil }
          return clip.id
        })
      if kept != selected { changed = true }
      selected = kept
      entries = next
      revision = generation
    }
  }

  private struct Filter: Hashable {
    let board: UUID?
    let selectedOnly: Bool
  }

  @concurrent private static func candidates(_ entries: [Clip]) async -> [Clip]? {
    let now = Date()
    var result = [Clip]()
    for item in entries {
      if Task.isCancelled { return nil }
      if ClipReadScope.eligible(item, now: now) { result.append(item) }
    }
    return result
  }

  private var scope: some View {
    let boards = model.history.boards
    let title = board == nil ? "全部候选" : boards.first { $0.id == board }?.name ?? "收藏板已删除"
    return Menu {
      Button("全部候选") {
        board = nil
        selectedOnly = false
        expanded = nil
      }
      ForEach(boards) { item in
        Button(item.name) {
          board = item.id
          selectedOnly = false
          expanded = nil
        }
      }
    } label: {
      Label(title, systemImage: "folder").lineLimit(1).truncationMode(.middle)
    }.clayMenu().frame(width: 170).help(title).accessibilityLabel("筛选候选收藏板")
      .accessibilityValue(title)
  }

  private func row(_ item: Clip) -> some View {
    let checked = selected.contains(item.id)
    let open = expanded == item.id
    let text = item.plainText ?? ""
    return HStack(alignment: .top, spacing: 8) {
      Button {
        if checked {
          selected.remove(item.id)
        } else if selected.count < 50 {
          selected.insert(item.id)
        }
        changed = false
      } label: {
        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
          .font(.system(size: 17)).foregroundStyle(checked ? Color.studioAccent : Color.ink)
          .frame(width: 28, height: 28).contentShape(Rectangle())
      }.buttonStyle(.plain).disabled(!checked && selected.count >= 50)
        .accessibilityLabel(checked ? "取消选中" : "选中此条纯文本")
        .accessibilityAddTraits(checked ? .isSelected : [])
      Text(verbatim: text).lineLimit(open ? nil : 1)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
      Button(open ? "收起" : "全文") { expanded = open ? nil : item.id }.fixedSize()
    }.clayRow()
  }
}
