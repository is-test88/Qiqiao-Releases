import SwiftUI
import UniformTypeIdentifiers

struct PickerBoards: View {
  @Bindable var session: PickerSession
  var compact = false
  @State private var overflow = false
  @State private var removing: ClipBoard?
  @State private var boardToken = UUID()
  private static let boardType = "local.qiqiao.board-order"

  private func provider(_ id: UUID) -> NSItemProvider {
    let data = Data((boardToken.uuidString + id.uuidString).utf8)
    let provider = NSItemProvider()
    provider.registerDataRepresentation(forTypeIdentifier: Self.boardType, visibility: .ownProcess) { finish in
      finish(data, nil)
      return nil
    }
    return provider
  }

  private func drop(_ providers: [NSItemProvider], onto board: ClipBoard) -> Bool {
    guard let source = providers.first(where: { $0.hasItemConformingToTypeIdentifier(Self.boardType) })
    else { return session.drop(on: board.id) }
    let token = boardToken.uuidString
    let owner = session
    source.loadDataRepresentation(forTypeIdentifier: Self.boardType) { data, _ in
      guard let data, let value = String(data: data, encoding: .utf8), value.hasPrefix(token),
        let id = UUID(uuidString: String(value.dropFirst(token.count))), id != board.id else { return }
      Task { @MainActor in
        guard owner.canOrganize, let index = owner.model.history.boards.firstIndex(of: board),
          owner.model.history.boards.contains(where: { $0.id == id }) else { return }
        owner.model.history.moveBoard(id, to: index)
      }
    }
    return true
  }

  private func tab(
    _ name: String, icon: String, color: Color, count: Int, active: Bool, action: @escaping () -> Void
  ) -> some View {
    let hint = icon == "folder.fill" ? "切换收藏板，右键编辑" : icon == "star.fill" ? "查看加星标的记录" : "查看剪贴板历史"
    return Button(action: action) {
      HStack(spacing: 5) {
        Image(systemName: icon).foregroundStyle(color).frame(width: 16)
        Text(verbatim: name).lineLimit(1).truncationMode(.middle)
          .frame(maxWidth: icon == "folder.fill" ? 140 : nil)
      }.padding(.horizontal, 10).frame(height: 28)
        .background {
          if active { RoundedRectangle(cornerRadius: 7).fill(Color.studioAccent.opacity(0.15)) }
        }.contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
      .panelHint("「\(name)」共 \(count) 条。" + hint)
      .disabled(session.draft != nil)
  }

  var body: some View {
    let boards = session.model.history.boards
    let scope = session.filter
    let entries = session.model.history.entries
    let counts = entries.reduce(into: [UUID: Int]()) { result, clip in
      if let id = clip.boardID { result[id, default: 0] += 1 }
    }
    HStack(spacing: 2) {
      tab("历史", icon: "clock", color: .studioAccent, count: entries.count,
          active: scope.boardID == nil && !scope.starred) { session.scope() }
      tab("星标", icon: "star.fill", color: .honey, count: entries.count(where: { $0.starred }),
          active: scope.starred) { session.scope(starred: true) }
        .onDrop(of: [UTType.item], isTargeted: nil) { _ in session.drop(on: nil) }
      Divider().frame(height: 17)
      Button { session.beginBoard() } label: {
        Image(systemName: "plus.circle.fill").frame(width: 28, height: 28)
      }.buttonStyle(.plain).panelHint("新建收藏板 ⇧⌘N").accessibilityLabel("新建收藏板")
        .disabled(session.draft != nil)

      ScrollViewReader { reader in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 2) {
            ForEach(boards) { board in
              if let draft = session.draft, draft.board?.id == board.id {
                InlineBoardName(session: session, draft: draft).id(draft.id)
              } else {
                tab(board.name, icon: "folder.fill", color: board.tint.color, count: counts[board.id, default: 0],
                    active: scope.boardID == board.id) { session.scope(board.id) }
                  .onDrag { provider(board.id) }
                  .onDrop(of: [Self.boardType, UTType.item.identifier], isTargeted: nil) { drop($0, onto: board) }
                  .id(board.id).contextMenu {
                    Button("重命名") { session.beginBoard(board) }
                    Menu("颜色") {
                      ForEach(ClipBoard.Tint.allCases, id: \.self) { tint in
                        Button {
                          guard session.canOrganize, session.model.history.boards.contains(board) else { return }
                          var updated = board
                          updated.tint = tint
                          session.model.history.saveBoard(updated)
                        } label: { Label(tint.rawValue, systemImage: tint == board.tint ? "checkmark" : "circle") }
                      }
                    }
                    Button("删除收藏板…", role: .destructive) { removing = board }
                  }
              }
            }
            if let draft = session.draft, draft.board == nil {
              InlineBoardName(session: session, draft: draft).id(draft.id)
            }
          }.fixedSize(horizontal: true, vertical: false)
        }.onScrollGeometryChange(for: Bool.self) { geometry in
          geometry.contentSize.width > geometry.containerSize.width + 1
        } action: { _, clipped in overflow = clipped }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
          // The overflow menu takes space after the initial scroll. Recenter the
          // selection when the final viewport is known, including mode switches.
          if width > 0, session.draft == nil, let id = scope.boardID {
            reader.scrollTo(id, anchor: .center)
          }
        }
        .onChange(of: session.draft?.id, initial: true) { _, id in
          if let id { reader.scrollTo(id, anchor: .trailing) }
          else if let board = scope.boardID { reader.scrollTo(board, anchor: .center) }
        }
        .onChange(of: scope.boardID, initial: true) { _, id in
          if session.draft == nil, let id { reader.scrollTo(id, anchor: .center) }
        }
      }
      HStack(spacing: 8) {
        if (overflow || compact && !boards.isEmpty) && session.draft == nil {
          Menu {
            ForEach(boards) { board in
              Button { session.scope(board.id) } label: {
                Label(board.name, systemImage: board.id == scope.boardID ? "checkmark" : "folder")
              }
            }
          } label: {
            Image(systemName: "chevron.down.circle").accessibilityLabel("所有收藏板")
          }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().panelHint("所有收藏板")
        }
      }.buttonStyle(.plain).padding(.horizontal, 9).frame(height: 26)
      if session.model.historyStorage.locked || !session.model.historyStorage.error.isEmpty {
        Image(systemName: "exclamationmark.triangle").panelHint("存档异常，请检查设置")
      } else if !session.model.historyStorage.enabled {
        Image(systemName: "clock").panelHint("仅本次使用")
      }
    }.font(.system(size: 13, weight: .medium)).frame(height: 30)
      .disabled(session.pendingUnpin != nil)
      .confirmationDialog("仅删除收藏板，保留其中的记录？", isPresented: Binding(
        get: { removing != nil }, set: { if !$0 { removing = nil } }
      ), titleVisibility: .visible, presenting: removing) { board in
        Button("删除「" + board.name + "」", role: .destructive) {
          guard session.canOrganize, session.model.history.boards.contains(board) else { return }
          session.model.history.removeBoard(board.id)
        }
        Button("取消", role: .cancel) {}
      }
  }
}

private struct InlineBoardName: View {
  let session: PickerSession
  @Bindable var draft: BoardDraft
  @FocusState private var focused: Bool

  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: "folder.fill").foregroundStyle(draft.tint.color)
      TextField("收藏板名称", text: $draft.name).textFieldStyle(.plain)
        .frame(width: 104).focused($focused)
        .onSubmit { session.saveInlineBoard(draft) }
        .onChange(of: draft.name) { _, _ in session.boardError = "" }
      Button { session.saveInlineBoard(draft) } label: { Image(systemName: "checkmark.circle.fill") }
        .foregroundStyle(Color.studioAccent).accessibilityLabel("保存收藏板").panelHint("保存收藏板 ↩")
      Button { session.draft = nil } label: { Image(systemName: "xmark.circle") }
        .accessibilityLabel("取消编辑").panelHint("取消编辑 Esc")
    }.buttonStyle(.plain).padding(.horizontal, 7).frame(height: 28)
      .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 7))
      .task { await Task.yield(); focused = true }
  }
}

struct PickerBoardMenu: View {
  let session: PickerSession
  let item: Clip

  var body: some View {
    let boards = session.model.history.boards
    let group = boards.first { $0.id == item.boardID }
    Menu {
      PickerDestinations(session: session, item: item)
    } label: {
      Label(group?.name ?? "收藏板", systemImage: group == nil ? "folder.badge.plus" : "folder.fill")
        .foregroundStyle(group?.tint.color ?? Color.clayCaption).lineLimit(1).truncationMode(
          .middle)
    }.menuStyle(.borderlessButton).frame(width: 94)
      .help((group?.name ?? "加入收藏板") + "\n" + item.created.formatted())
      .disabled(!session.canOrganize)
  }
}

struct PickerDestinations: View {
  let session: PickerSession
  let item: Clip

  var body: some View {
    let boards = session.model.history.boards
    let group = boards.first { $0.id == item.boardID }
    ForEach(boards) { board in
      Button {
        session.organize(item, .move(board.id))
      } label: {
        Label(board.name, systemImage: group == board ? "checkmark" : "folder")
      }
    }
    if group != nil {
      Button("移出收藏板并加星标") { session.organize(item, .move(nil)) }
    }
    Button("新建收藏板…") { session.beginBoard(item: item) }
  }
}

// Capture the source before moving focus to the board search field.
@MainActor @Observable final class PickerDestination {
  let item: ClipVersion
  let generation: Int
  var query = "" { didSet { index = 0 } }
  private(set) var index = 0

  init(item: ClipVersion, generation: Int) {
    self.item = item
    self.generation = generation
  }

  func matches(_ boards: [ClipBoard]) -> [ClipBoard] {
    let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return key.isEmpty ? boards : boards.filter { $0.name.localizedCaseInsensitiveContains(key) }
  }

  func current(in boards: [ClipBoard]) -> ClipBoard? {
    let choices = matches(boards)
    return choices.indices.contains(index) ? choices[index] : nil
  }

  func step(_ delta: Int, in boards: [ClipBoard]) {
    index = max(0, min(index + delta, matches(boards).count - 1))
  }
}

struct PickerDestinationView: View {
  let session: PickerSession
  @Bindable var destination: PickerDestination
  @FocusState private var focused: Bool

  var body: some View {
    let choices = destination.matches(session.model.history.boards)
    VStack(spacing: 8) {
      HStack {
        TextField("搜索收藏板", text: $destination.query).focused($focused)
        Button("取消") { session.destination = nil }
      }
      if choices.isEmpty {
        Text("没有匹配的收藏板").foregroundStyle(.secondary)
      } else {
        ScrollViewReader { reader in
          ScrollView {
            LazyVStack(spacing: 2) {
              ForEach(choices.indices, id: \.self) { i in
                let board = choices[i]
                Button { session.fileSelected(in: board) } label: {
                  HStack {
                    Circle().fill(board.tint.color).frame(width: 9, height: 9)
                    Text(verbatim: board.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("↩").opacity(i == destination.index ? 1 : 0).accessibilityHidden(true)
                  }.padding(6).contentShape(Rectangle())
                    .background(Color.studioAccent.opacity(i == destination.index ? 0.16 : 0),
                      in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain).id(i).help(board.name)
                  .accessibilityAddTraits(i == destination.index ? .isSelected : [])
              }
            }
          }.frame(height: min(180, CGFloat(choices.count) * 34))
            .onChange(of: destination.index) { _, i in reader.scrollTo(i) }
        }
      }
      if destination.query.isEmpty {
        Button("新建收藏板…") {
          session.destination = nil
          if session.rows.indices.contains(session.index),
            destination.item.matches(session.rows[session.index]),
            destination.generation == session.model.historyGeneration {
            session.beginBoard(item: session.rows[session.index])
          } else { session.message = "记录已变化，请重新选择" }
        }
      }
    }.padding(12).frame(width: 282)
      .background {
        RoundedRectangle(cornerRadius: 12).fill(.regularMaterial)
          .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
      }.onAppear { focused = true }
  }
}
