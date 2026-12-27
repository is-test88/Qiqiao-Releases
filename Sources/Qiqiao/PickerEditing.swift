import SwiftUI

@MainActor enum PickerWork {
  case exchange, filters
  case remove(Clip, Int)
  case create
  case rich(Clip, Data)
  case rename(CardRename)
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
    } else if action == "r", canOrganize { work = .rename(CardRename(live)) }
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
    var original: Clip?
    if let source {
      guard let i = next.entries.firstIndex(where: ClipVersion(source).matches),
        next.entries[i].parts == source.parts, next.entries[i].nickname == source.nickname
      else { return false }
      original = next.entries[i]
      next.entries[i].nickname = trimmed.isEmpty ? nil : trimmed
      guard next.entries[i].validNickname else { return false }
      if next.entries[i].nickname == source.nickname { work = nil; return true }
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
    let previous = request
    model.history = next
    if let original {
      keepPageAfterRename(previous)
      rememberOrganization([original])
    }
    work = nil
    return true
  }
}

@MainActor @Observable final class CardRename {
  let source: Clip
  var text: String
  var error = ""
  init(_ item: Clip) {
    source = item
    text = item.nickname ?? ""
  }
}

struct InlineCardName: View {
  let session: PickerSession
  @Bindable var draft: CardRename
  @FocusState private var focused: Bool

  var body: some View {
    HStack(spacing: 4) {
      TextField("卡片名称", text: $draft.text)
        .lineLimit(1).frame(minWidth: 0, maxWidth: .infinity)
        .textFieldStyle(.plain).font(.system(size: 13, weight: .semibold))
        .focused($focused).onSubmit(save)
        .onChange(of: draft.text) { draft.error = "" }
        .padding(.horizontal, 6).frame(height: 26)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.studioAccent))
        .help("最多 80 个字符，留空恢复来源名称")
      Button { session.work = nil } label: {
        Image(systemName: "xmark").frame(width: 22, height: 26)
      }.accessibilityLabel("取消重命名").help("取消 Esc")
      Button(action: save) {
        Image(systemName: "checkmark").fontWeight(.bold).foregroundStyle(Color.studioAccent)
          .frame(width: 22, height: 26)
      }.accessibilityLabel("保存名称").help("保存 ↩")
    }.buttonStyle(.plain)
      .task { await Task.yield(); focused = true }
  }

  private func save() {
    guard session.renaming === draft else { return }
    if !session.saveEntry(draft.text, renaming: draft.source) {
      draft.error = draft.text.count > 80 ? "名称最多 80 个字符" : "名称无效或原记录已变化"
      focused = true
    }
  }
}

struct PickerEntryForm: View {
  let session: PickerSession
  @State private var text = ""
  @State private var problem = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("新建文本").font(.title2.bold())
      DraftEditor(text: $text, title: "新建文本", close: { session.work = nil }).padding(12).bed(12)
      HStack {
        Text(problem).foregroundStyle(.red)
        Spacer()
        Button("取消") { session.work = nil }
        Button("保存文本") {
          if !session.saveEntry(text, renaming: nil) {
            problem = "请检查空白、重复内容、1 MiB 上限或收藏板状态"
          }
        }.buttonStyle(ClayButton(primary: true)).keyboardShortcut(.return, modifiers: .command)
      }
    }.padding().frame(maxWidth: .infinity)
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
    }.frame(maxWidth: .infinity).padding()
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
            Text(name.isEmpty ? "未知来源" : name).tag(Optional(name))
          }
        }
        Picker("收藏板", selection: $draft.boardID) {
          Text("全部收藏板及未归类").tag(UUID?.none)
          ForEach(session.model.history.boards) { Text($0.name).tag(Optional($0.id)) }
        }
        Toggle("只看收藏", isOn: $draft.pinned)
      }
      HStack {
        Button("重置筛选") { draft = ClipFilter() }
        Spacer()
        Button("取消") { session.work = nil }
        Button("应用筛选") { session.filter = draft; session.work = nil }
          .keyboardShortcut(.defaultAction)
          .disabled(draft.boardID.map { id in !session.model.history.boards.contains { $0.id == id } } ?? false)
      }
    }.padding().frame(maxWidth: .infinity).onAppear { draft = session.filter }
  }
}
