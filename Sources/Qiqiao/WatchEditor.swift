import SwiftUI

struct WatchEditor: View {
  let model: Model
  let close: () -> Void
  @State private var filter = WatchFilter.screenshots
  @State private var keyword = ""
  @State private var picker: UUID?
  @State private var validation: Task<Void, Never>?

  private let scope = "只收集该文件夹新增的文件，不含子文件夹。退出七巧后停止收集，已收文件按暂存架设置保留。"

  @Environment(\.studio) private var studio

  var body: some View {
    VStack(spacing: 7) {
      HStack {
        Label("自动接收", systemImage: "folder.badge.plus").font(.headline)
        Spacer()
        Text("添加到「" + model.deck.current.name + "」")
          .font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
          .help("新规则的目标架 · " + model.deck.current.name)
        Button("完成", action: close).buttonStyle(ClayButton(primary: true))
      }
      HStack(spacing: 9) {
        ClaySegments(values: WatchFilter.allCases, selection: $filter) { $0.rawValue }
          .frame(width: 248).accessibilityLabel("接收类型")
        TextField("文件名包含（可选）", text: $keyword)
          .accessibilityLabel("文件名包含的文字，可选")
          .textFieldStyle(.plain).padding(.horizontal, 10).frame(height: 28).bed(11)
        Button(validation == nil ? "选择文件夹…" : "正在检查…", action: choose)
          .buttonStyle(ClayButton()).fixedSize()
      }.disabled(validation != nil || !model.acceptsShelfFiles)
      entries.frame(height: studio ? nil : 78).frame(maxHeight: studio ? .infinity : nil, alignment: .top)
      Text(scope)
        .font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 12).padding(.vertical, studio ? 14 : 0)
      .background(studio ? Color.studioPanel : .clear, in: RoundedRectangle(cornerRadius: 12))
      .foregroundStyle(Color.ink)
    .onDisappear {
      picker = nil
      validation?.cancel()
      validation = nil
    }
  }

  @ViewBuilder private var entries: some View {
    if model.folderWatch.rows.isEmpty {
      Text("自动接收已关闭。选择文件夹后开始接收。").frame(maxWidth: .infinity).clayRow()
    } else {
      ClayScroll {
        LazyVStack(spacing: 4) {
          ForEach(model.folderWatch.rows, id: \.id) { row in
            rule(row)
          }
        }
      }
    }
  }

  private func rule(_ row: WatchRow) -> some View {
    let page = model.deck.pages.first { $0.id == row.page }
    let destination = page?.name ?? "目标架已关闭"
    let type = row.filter.rawValue + (row.keyword.isEmpty ? "" : " · 含「" + row.keyword + "」")
    let details = [row.name, type, "接收到" + destination, row.status].joined(separator: "，")
    let action = row.paused ? "继续" : "暂停"
    return HStack(spacing: 8) {
      HStack(spacing: 8) {
        Image(systemName: "folder.fill").foregroundStyle(Color.honey)
        Text(row.name).fontWeight(.semibold).frame(maxWidth: 112, alignment: .leading)
        Text(type).frame(maxWidth: 100, alignment: .leading)
        Image(systemName: "arrow.right").font(.caption)
        Text(destination).frame(maxWidth: 100, alignment: .leading)
        Text(row.status).frame(maxWidth: .infinity, alignment: .trailing)
      }.font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
        .help(details).accessibilityElement(children: .ignore).accessibilityLabel(details)
      Button(action) { model.folderWatch.toggle(row.id, model: model) }
        .buttonStyle(ClayButton()).fixedSize().disabled(row.paused && page == nil)
        .accessibilityLabel(action + "接收，" + details)
      Button("移除") {
        model.folderWatch.remove(row.id)
        model.say("已移除规则，已收文件保留")
      }.buttonStyle(ClayButton()).fixedSize().accessibilityLabel("移除规则，" + details).panelHint("移除这条自动接收规则")
    }.clayRow()
  }

  private func choose() {
    guard picker == nil, validation == nil, model.acceptsShelfFiles, NSApp.modalWindow == nil else {
      return
    }
    guard model.folderWatch.rows.count < 8 else {
      model.say("最多同时设置 8 条规则，请先移除一条")
      return
    }
    guard !model.shelfStorage.locked,
      !model.shelfStorage.enabled || model.shelfStorage.error.isEmpty
    else {
      model.say("请先在设置中处理暂存架存档错误")
      return
    }
    let page = model.deck.selected
    let name = model.deck.current.name
    let type = filter
    guard keyword.prefix(81).count <= 80 else {
      model.say("文件名关键词最多 80 个字符")
      return
    }
    let text = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    guard keyword.isEmpty || !text.isEmpty,
      keyword.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    else {
      model.say("请输入有效的文件名片段，或留空")
      return
    }
    let condition = type.rawValue + (text.isEmpty ? "" : "，文件名包含「" + text + "」")
    let panel = NSOpenPanel()
    panel.level = .floating
    panel.title = "选择自动接收文件夹"
    panel.message = "将" + condition + "加入「" + name + "」。" + scope
    panel.prompt = "选择并接收"
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = false
    panel.allowsMultipleSelection = false
    panel.resolvesAliases = false
    panel.treatsFilePackagesAsDirectories = false
    let request = UUID()
    picker = request
    let result = panel.runModal()
    guard picker == request else { return }
    picker = nil
    guard result == .OK else { return }
    guard panel.urls.count == 1, let folder = panel.url, folder.path != "/",
      ShelfIntake.local(folder)
    else {
      model.say("请选择一个本机文件夹")
      return
    }
    validation = Task {
      let valid = await Self.localDirectory(folder)
      guard !Task.isCancelled else { return }
      validation = nil
      guard valid else {
        model.say("请选择可访问的本机文件夹，不支持别名、链接或网络卷")
        return
      }
      guard model.acceptsShelfFiles, !model.shelfStorage.locked,
        model.deck.pages.contains(where: { $0.id == page })
      else {
        model.say("目标架不可用，未开启自动接收")
        return
      }
      model.folderWatch.start(folder: folder, page: page, filter: type, keyword: text, model: model)
    }
  }

  @concurrent private static func localDirectory(_ folder: URL) async -> Bool {
    let scoped = folder.startAccessingSecurityScopedResource()
    defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
    guard
      let info = try? folder.resourceValues(forKeys: [
        .isDirectoryKey, .isAliasFileKey, .isSymbolicLinkKey, .isPackageKey, .volumeIsLocalKey,
      ])
    else { return false }
    return info.isDirectory == true && info.volumeIsLocal == true && info.isAliasFile == false
      && info.isSymbolicLink == false && info.isPackage == false
  }
}
