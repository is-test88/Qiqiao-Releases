import Foundation
import Observation

enum WatchFilter: String, CaseIterable, Codable, Sendable {
  case screenshots = "截图", images = "图片", pdf = "PDF", all = "所有文件"
}

struct WatchRow: Identifiable {
  let id = UUID()
  let name: String
  let page: UUID
  let filter: WatchFilter
  let keyword: String
  var status = "准备中"
  var paused = false
  var ready = false
  var count = 0
  var skipped = 0
}

@MainActor @Observable final class FolderWatch {
  private struct Grant {
    let folder: URL
    let identity: String
    var run = UUID()
    var task: Task<Void, Never>?

    static func identify(_ folder: URL) -> String? {
      guard folder.isFileURL, folder.path != "/" else { return nil }
      var info = stat()
      guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
      return "\(info.st_dev):\(info.st_ino):\(info.st_birthtimespec.tv_sec):\(info.st_birthtimespec.tv_nsec)"
    }
  }
  private(set) var rows: [WatchRow] = []
  @ObservationIgnored private var grants: [UUID: Grant] = [:]

  func start(folder: URL, page: UUID, filter: WatchFilter, keyword: String, model: Model) {
    guard model.deck.pages.contains(where: { $0.id == page }), !model.shelfStorage.restoring
    else { model.say("暂存架已变更，请重新选择"); return }
    guard rows.count < 8 else { model.say("最多同时设置 8 条规则"); return }
    let access = ShelfAccess(folder)
    defer { withExtendedLifetime(access) {} }
    guard let identity = Grant.identify(folder) else {
      model.say("请选择可读取的本地文件夹"); return
    }
    let word = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    guard word.count <= 80 else { model.say("关键词最多 80 个字符"); return }
    guard !rows.contains(where: {
      grants[$0.id]?.identity == identity && $0.page == page && $0.filter == filter
        && $0.keyword.caseInsensitiveCompare(word) == .orderedSame
    }) else { model.say("已有相同的接收规则"); return }
    let row = WatchRow(name: folder.lastPathComponent, page: page, filter: filter, keyword: word)
    grants[row.id] = Grant(folder: folder, identity: identity)
    rows.append(row)
    launch(row, model: model)
  }

  private func launch(_ row: WatchRow, model: Model) {
    let id = row.id
    guard let grant = grants[id] else { return }
    let folder = grant.folder, token = UUID(), identity = grant.identity
    grants[id]?.run = token
    grants[id]?.task = Task { [weak self, weak model] in
      guard !Task.isCancelled, self?.grants[id]?.run == token else { return }
      let access = ShelfAccess(folder)
      defer { withExtendedLifetime(access) {} }
      guard Grant.identify(folder) == identity else {
        self?.pause(id, message: "目录已变，请移除后重选")
        return
      }
      do {
        try await WatchStream.run(folder: folder, filter: row.filter, keyword: row.keyword) {
          [weak self, weak model] items in
          guard let self, let model, self.grants[id]?.run == token else { return true }
          return await self.receive(items, id: id, token: token, model: model)
        }
      } catch {
        guard !Task.isCancelled, self?.grants[id]?.run == token else { return }
        self?.pause(id, message: (error as? LocalizedError)?.errorDescription ?? "请检查目录或重新选择")
      }
    }
  }

  private func receive(_ items: [WatchItem], id: UUID, token: UUID, model: Model) async -> Bool {
    guard let i = rows.firstIndex(where: { $0.id == id }) else { return true }
    let page = rows[i].page
    if model.shelfStorage.locked || (model.shelfStorage.enabled && !model.shelfStorage.error.isEmpty) {
      pause(id, message: "请先处理存档错误")
      return true
    }
    if items.isEmpty {
      rows[i].ready = true
      rows[i].status = "接收中"
      return true
    }
    guard !model.terminationPending, model.acceptsShelfFiles else { return false }
    var added = 0, skipped = 0
    do {
      let delivery = try await WatchDelivery.prepare(items)
      guard current(id, token) else { return true }
      guard !model.terminationPending, model.acceptsShelfFiles else { return false }
      added = try delivery.apply(to: model, page: page)
    } catch {
      guard current(id, token) else { return true }
      if items.count > 1 {
        for item in items {
          guard current(id, token) else { return true }
          if !(await receive([item], id: id, token: token, model: model)) { return false }
        }
        return true
      }
      skipped = 1
    }
    guard let index = rows.firstIndex(where: { $0.id == id }) else { return true }
    rows[index].count += added
    rows[index].skipped += skipped
    let total = rows[index].skipped
    rows[index].status = "已接收 \(rows[index].count) 项" + (total > 0 ? "，跳过 \(total) 项" : "")
    return true
  }

  private func current(_ id: UUID, _ token: UUID) -> Bool {
    guard !Task.isCancelled, let grant = grants[id], grant.run == token else { return false }
    guard Grant.identify(grant.folder) == grant.identity else {
      pause(id, message: "目录已变，请重新选择")
      return false
    }
    return true
  }

  private func pause(_ id: UUID, message: String) {
    guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
    grants[id]?.run = UUID()
    grants[id]?.task?.cancel()
    grants[id]?.task = nil
    rows[i].paused = true
    rows[i].ready = false
    rows[i].status = message
  }

  func toggle(_ id: UUID, model: Model) {
    guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
    if rows[i].paused {
      rows[i].paused = false
      rows[i].status = "准备中"
      launch(rows[i], model: model)
    } else { pause(id, message: "已暂停") }
  }

  func remove(_ id: UUID) {
    grants.removeValue(forKey: id)?.task?.cancel()
    rows.removeAll { $0.id == id }
  }
  func prune(_ deck: ShelfDeck) {
    for row in rows where !deck.pages.contains(where: { $0.id == row.page }) { remove(row.id) }
  }
  func suspend() {
    for row in rows where !row.paused { pause(row.id, message: "已暂停，点继续恢复") }
  }
  func stop() {
    for row in rows { remove(row.id) }
  }

  #if PREVIEW_FIXTURES
    func preview(page: UUID, paused: Bool) {
      rows = [WatchRow(name: "屏幕快照", page: page, filter: .screenshots, keyword: "",
                       status: paused ? "已暂停" : "已收 12", paused: paused, ready: !paused)]
    }
  #endif
}
