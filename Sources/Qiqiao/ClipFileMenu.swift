import SwiftUI

struct ClipFileMenu: View {
  let model: Model
  let item: Clip

  var body: some View {
    let request = ClipShelf(item)
    let files = request?.files ?? ClipFiles(item)
    if files.entries.count == 1 {
      Button("在访达显示") { reveal(files) }
    } else if files.entries.count > 1 {
      Menu("在访达显示") {
        Button("显示全部 \(files.entries.count) 项") { reveal(files) }
        Divider()
        ForEach(files.entries) { entry in
          Button(entry.label) { reveal(files, only: entry.id) }
        }
      }
    }
    if let request {
      Menu {
        Button("新建暂存架") { send(request, to: .new) }
          .disabled(model.deck.pages.count >= ShelfDeck.maxPages)
        Divider()
        ForEach(model.deck.pages.sorted { $0.pinned && !$1.pinned }) { page in
          Button {
            send(request, to: .page(page.id))
          } label: {
            Label(
              page.name + " · " + String(page.shelf.urls.count),
              systemImage: page.pinned ? "pin.fill" : "folder")
          }
        }
      } label: {
        Label("加入暂存架", systemImage: "tray.and.arrow.down")
      }
    }
  }

  private func send(_ request: ClipShelf, to target: ShelfTarget) {
    Task { @MainActor in
      guard canSend(request, to: target) else { return }
      let selection = await request.files.selection()
      guard canSend(request, to: target) else { return }
      switch selection {
      case .ready(let urls): _ = model.add(urls, to: target)
      case .unavailable(let reason): model.say(reason)
      }
    }
  }

  private func canSend(_ request: ClipShelf, to target: ShelfTarget) -> Bool {
    guard !Task.isCancelled, NSApp.isActive, model.tab == .paste, !model.settings,
      model.query.isEmpty
    else { return false }
    guard !model.historyStorage.restoring, !model.historyStorage.locked,
      !model.shelfStorage.locked, model.acceptsShelfFiles
    else {
      model.say("请先完成当前操作或检查存档状态")
      return false
    }
    do {
      try request.validate(target, entries: model.history.entries, deck: model.deck)
      return true
    } catch {
      model.say(error.rawValue)
      return false
    }
  }

  private func reveal(_ files: ClipFiles, only index: Int? = nil) {
    Task { @MainActor in
      let selection = await files.selection(only: index)
      guard !Task.isCancelled, NSApp.isActive, model.tab == .paste, !model.settings else { return }
      guard model.history.entries.contains(where: { $0.id == item.id && $0.parts == item.parts })
      else {
        model.say("记录已变化，请重新选择")
        return
      }
      switch selection {
      case .ready(let urls): NSWorkspace.shared.activateFileViewerSelecting(urls)
      case .unavailable(let reason): model.say(reason)
      }
    }
  }
}
