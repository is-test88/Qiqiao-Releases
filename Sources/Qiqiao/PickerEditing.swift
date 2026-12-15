import SwiftUI

@MainActor enum PickerWork {
  case exchange, filters
  case remove(Clip, Int)
  case create
  case rich(Clip, Data)
  case rename(Clip)
  case edit(ClipEditor)
}

extension PickerSession {
  func confirmRemoval(_ item: Clip, generation: Int) {
    defer { work = nil }
    guard canOrganize, generation == model.historyGeneration,
      case .remove(let proposed, let revision) = work, revision == generation,
      ClipVersion(proposed).matches(item), !item.pinned,
      let i = model.history.entries.firstIndex(where: ClipVersion(item).matches),
      !model.history.entries[i].pinned else { message = "记录已变化，未删除"; return }
    model.history.entries.remove(at: i)
  }

  func beginWork(_ action: String, item: Clip? = nil) {
    guard active, work == nil, batch == nil, draft == nil, pendingUnpin == nil else { return }
    if action == "n" {
      guard canOrganize else { message = "请先检查历史存档"; return }
      work = .create
      return
    }
    let current = rows
    guard let candidate = item ?? (current.indices.contains(index) ? current[index] : nil),
      let live = current.first(where: ClipVersion(candidate).matches) else { return }
    select(live)
    if action == "delete", canOrganize {
      guard !live.pinned else { message = "请先取消固定，再删除"; return }
      work = .remove(live, model.historyGeneration)
    } else if action == "r", canOrganize { work = .rename(live) }
    else if action == "e", live.parts.count == 1,
      let bytes = live.parts.first?[NSPasteboard.PasteboardType.rtf.rawValue] ?? live.parts.first?[NSPasteboard.PasteboardType.html.rawValue] {
      work = .rich(live, bytes)
    }
    else if action == "e", let editor = ClipEditor(copy: live) { work = .edit(editor) }
    else { message = "当前记录无法编辑" }
  }

  func saveEntry(_ text: String, renaming source: Clip?) -> Bool {
    guard canOrganize else { return false }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    var next = model.history
    if let source {
      guard let i = next.entries.firstIndex(where: ClipVersion(source).matches),
        next.entries[i].parts == source.parts, next.entries[i].nickname == source.nickname
      else { return false }
      next.entries[i].nickname = trimmed.isEmpty ? nil : trimmed
      guard next.entries[i].validNickname else { return false }
      selected = source.id
    } else {
      guard !trimmed.isEmpty, text.utf8.count <= 1_048_576 else { return false }
      var clip = Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)]],
        title: String(text.prefix(180)), source: "七巧", size: text.utf8.count)
      clip.pinned = filter.pinned || filter.boardID != nil
      clip.boardID = filter.boardID
      guard clip.boardID == nil || next.boards.contains(where: { $0.id == clip.boardID }),
        !next.entries.contains(where: { $0.parts == clip.parts }), next.add(clip) else { return false }
      query = ""
      filter = ClipFilter()
      scope(clip.boardID, pinned: clip.pinned && clip.boardID == nil)
      selected = clip.id
    }
    model.history = next
    if let source {
      rememberOrganization([source])
    }
    work = nil
    return true
  }
}

struct PickerEntryForm: View {
  let session: PickerSession
  let source: Clip?
  @State private var text = ""
  @State private var problem = ""
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(source == nil ? "新建文本" : "重命名卡片").font(.title2.bold())
      if let source {
        TextField("留空恢复来源名称", text: $text)
          .focused($focused).onAppear { text = source.nickname ?? ""; focused = true }
          .onSubmit(save)
        Text("最多 80 个字符，原文及来源保持不变").foregroundStyle(.secondary)
      } else {
        DraftEditor(text: $text, title: "新建文本", close: { session.work = nil }).padding(12).bed(12)
      }
      HStack {
        Text(problem).foregroundStyle(.red)
        Spacer()
        Button("取消") { session.work = nil }
        Button("保存", action: save).buttonStyle(ClayButton(primary: true))
          .keyboardShortcut(.return, modifiers: .command)
      }
    }.padding().frame(maxWidth: 780)
  }

  private func save() {
    if !session.saveEntry(text, renaming: source) {
      problem = source == nil ? "请检查空白、重复内容、1 MiB 上限或分组状态" : "名称无效或原记录已变化"
    }
  }
}

extension PickerSession {
  func openItem(_ item: Clip) {
    let stamp = ClipVersion(item)
    guard active, rows.contains(where: stamp.matches) else { return }
    if ClipKind.file.includes(item) {
      Task { [weak self] in
        let result = await ClipFiles(item).selection()
        guard let self, active, work == nil, rows.contains(where: stamp.matches) else { return }
        switch result {
        case .ready(let urls): close(); NSWorkspace.shared.activateFileViewerSelecting(urls)
        case .unavailable(let reason): message = reason
        }
      }
    } else if item.parts.count == 1, item.size <= 64 * 1024, let text = item.plainText,
      let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
      ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false,
      url.user == nil, url.password == nil {
      if NSWorkspace.shared.open(url) { close() } else { message = "无法打开网址" }
    } else { message = "请选择链接或文件" }
  }
}

struct PickerRemoval: View {
  let session: PickerSession
  let item: Clip
  let generation: Int
  var body: some View {
    VStack(spacing: 14) {
      Text("删除这条剪贴板记录？").font(.title2.bold())
      Text(verbatim: item.cardName).font(.headline).lineLimit(2)
      Text(verbatim: item.title).lineLimit(3).truncationMode(.middle)
      Text("只从历史中删除，原文件和已共享的副本会保留。").foregroundStyle(Color.clayDetail)
      HStack {
        Button("取消") { session.work = nil }
        Button("删除记录", role: .destructive) { session.confirmRemoval(item, generation: generation) }
      }
    }.frame(maxWidth: 460).padding()
  }
}

struct PickerFilterForm: View {
  let session: PickerSession
  @State private var draft = ClipFilter()
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("筛选剪贴板").font(.title2.bold())
      Form {
        Picker("内容类型", selection: $draft.kind) {
          ForEach(ClipKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        Picker("复制时间", selection: $draft.age) {
          ForEach(ClipAge.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        Picker("来源", selection: $draft.source) {
          Text("全部来源").tag(String?.none)
          ForEach(session.page?.sources ?? [], id: \.self) { name in
            Text(name.isEmpty ? "来源未知" : name).tag(Optional(name))
          }
        }
        Picker("分组", selection: $draft.boardID) {
          Text("全部分组及未分组").tag(UUID?.none)
          ForEach(session.model.history.boards) { Text($0.name).tag(Optional($0.id)) }
        }
        Toggle("只看已固定", isOn: $draft.pinned)
      }
      HStack {
        Button("重置") { draft = ClipFilter() }
        Spacer()
        Button("取消") { session.work = nil }
        Button("应用筛选") { session.filter = draft; session.work = nil }
          .keyboardShortcut(.defaultAction)
          .disabled(draft.boardID.map { id in !session.model.history.boards.contains { $0.id == id } } ?? false)
      }
    }.padding().frame(maxWidth: 440).onAppear { draft = session.filter }
  }
}
