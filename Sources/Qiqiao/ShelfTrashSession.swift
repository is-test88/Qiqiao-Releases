import Foundation
import Observation

@MainActor @Observable final class ShelfTrashSession {
  struct Request: Identifiable {
    let id = UUID()
    let urls: [URL]
    fileprivate let files: [ShelfTrash]
    fileprivate let page: UUID
    fileprivate let revision: UUID
    fileprivate let selection: UUID
    fileprivate let scopes: [ShelfAccess]
  }

  private struct Record {
    let receipt: ShelfTrash.Receipt
    let placement: ShelfDeck.TrashPlacement
  }

  private let trash: @Sendable (URL) throws -> URL
  private var pending: UUID?
  private var history: [[Record]] = []
  private(set) var busy = false
  private(set) var message = ""
  var undoCount: Int { history.last?.count ?? 0 }

  init(trash: @escaping @Sendable (URL) throws -> URL = ShelfTrash.systemTrash) {
    self.trash = trash
  }

  func dismiss() {
    guard !busy else { return }
    _ = history.popLast()
    message = history.isEmpty ? "" : "仍可撤销上一批原件的移动"
  }

  private func available(_ model: Model) -> Bool {
    !Task.isCancelled && model.acceptsShelfFiles && !model.shelfStorage.locked
  }

  private func current(_ request: Request, _ model: Model) -> Bool {
    available(model) && model.deck.selected == request.page
      && model.deck.fileRevision == request.revision
      && model.shelfSelectionRevision == request.selection
  }

  func prepare(_ urls: [URL], on page: UUID, model: Model) async -> Request? {
    guard !busy else { return nil }
    pending = nil
    let shelf = model.shelf
    guard available(model), !model.shelfActionRunner.busy, page == model.deck.selected,
      !urls.isEmpty, Set(urls).count == urls.count, Set(urls).isSubset(of: shelf.urls),
      shelf.missing.isDisjoint(with: urls),
      urls.allSatisfy({ shelf.accesses[$0]?.owns($0) != true })
    else {
      message = "请先选中可用的原文件，临时内容请先导出"
      return nil
    }
    busy = true
    defer { busy = false }
    let revision = model.deck.fileRevision
    let selection = model.shelfSelectionRevision
    do {
      let files = try await Task.detached(priority: .userInitiated) {
        try urls.map { url in
          guard !ShelfScratch.isTemporary(url), !ShelfLink.referencesPromise(url)
          else { throw ShelfMovePlan.Failure.temporary }
          return try ShelfTrash(url)
        }
      }.value
      let request = Request(
        urls: urls, files: files, page: page, revision: revision,
        selection: selection, scopes: urls.compactMap { shelf.accesses[$0] })
      guard current(request, model), !model.shelfActionRunner.busy
      else { throw ShelfMovePlan.Failure.changed }
      pending = request.id
      message = ""
      return request
    } catch {
      message = error.localizedDescription
      return nil
    }
  }

  // Never retain a folder grant in undo history. Ask again if restoration needs it.
  private func grants(_ urls: [URL]) throws -> [ShelfAccess] {
    guard AppEnvironment.sandboxed else { return [] }
    var seen = Set<String>()
    var scopes = [ShelfAccess]()
    for url in urls {
      let parent = url.deletingLastPathComponent()
      guard seen.insert(parent.path).inserted,
        !FileManager.default.isWritableFile(atPath: parent.path)
      else { continue }
      guard let chosen = ShelfMoveDialogs().authorize(parent),
        chosen.standardizedFileURL.path == parent.standardizedFileURL.path
      else { throw ShelfMovePlan.Failure.permission }
      if let scope = ShelfAccess(chosen) { scopes.append(scope) }
    }
    return scopes
  }

  func confirm(_ request: Request, model: Model) async {
    guard !busy, pending == request.id else { return }
    pending = nil
    guard current(request, model), !model.shelfActionRunner.busy else {
      message = "暂存架已变化，请重新选择原件"
      return
    }
    busy = true
    defer { busy = false }
    await model.shelfActionRunner.writeOriginals { [self] in
      do {
        let scopes = try grants(request.urls)
        defer { withExtendedLifetime((request.scopes, scopes)) {} }
        guard current(request, model) else { throw ShelfMovePlan.Failure.changed }
        var completed = [Record]()
        var uncertain = 0
        var reason = ""
        var revision = request.revision
        for file in request.files {
          guard available(model), model.deck.fileRevision == revision,
            model.shelfSelectionRevision == request.selection
          else {
            reason = "暂存架已变化，已停止"
            break
          }
          do {
            let receipt = try await Task.detached(priority: .userInitiated) { [trash] in
              try file.perform(using: trash)
            }.value
            let changed = revision != model.deck.fileRevision
            let placement = model.deck.detachTrashed(file.source)
            completed.append(Record(receipt: receipt, placement: placement))
            if changed {
              reason = "暂存架已变化，已停止"
              break
            }
          } catch ShelfTrash.Failure.committed {
            _ = model.deck.detachTrashed(file.source)
            uncertain += 1
            reason = "有移动无法核对，请在访达检查废纸篓和原位置"
            break
          } catch {
            reason = error.localizedDescription
          }
          revision = model.deck.fileRevision
        }
        if !completed.isEmpty { history.append(completed) }
        let remaining = request.files.count - completed.count - uncertain
        message =
          "已移至废纸篓 \(completed.count) 项"
          + (remaining > 0 ? "，未完成 \(remaining) 项" : "")
          + (reason.isEmpty ? "" : "。" + reason)
      } catch { message = error.localizedDescription }
    }
  }

  func undo(model: Model) async {
    guard !busy, !model.shelfActionRunner.busy, available(model), let batch = history.last
    else { return }
    pending = nil
    busy = true
    defer { busy = false }
    await model.shelfActionRunner.writeOriginals { [self] in
      do {
        let scopes = try grants(batch.map { $0.receipt.source })
        defer { withExtendedLifetime(scopes) {} }
        guard available(model) else { throw ShelfMovePlan.Failure.changed }
        var retry = [Record]()
        var restored = 0
        var reason = ""
        for item in batch.reversed() {
          let receipt = item.receipt
          do {
            let access = try await Task.detached(priority: .userInitiated) {
              () throws -> ShelfAccess? in
              try receipt.restore()
              guard receipt.matchesRestored(receipt.source) else {
                throw ShelfTrash.Failure.committed
              }
              guard AppEnvironment.sandboxed, !ShelfAccess.insideContainer(receipt.source) else {
                return nil
              }
              guard let resolved = (try? ShelfLink.make(receipt.source))?.resolve(),
                resolved.url.standardizedFileURL.path == receipt.source.standardizedFileURL.path,
                receipt.matchesRestored(resolved.url), let grant = resolved.access
              else { throw ShelfTrash.Failure.committed }
              return grant
            }.value
            restored += 1
            if !model.deck.restoreTrashed(item.placement, access: access) {
              reason = "部分暂存架已变化，请重新添加原件"
            }
          } catch ShelfTrash.Failure.committed {
            reason = "移动已执行，请在访达核对原位置并重新添加"
          } catch {
            retry.append(item)
            reason = "请检查同名文件、原文件夹或废纸篓后重试"
          }
        }
        history.removeLast()
        if !retry.isEmpty { history.append(Array(retry.reversed())) }
        message =
          "已恢复 \(restored) 项"
          + (retry.isEmpty ? "" : "，\(retry.count) 项未恢复")
          + (reason.isEmpty ? "" : "。" + reason)
      } catch { message = error.localizedDescription }
    }
  }
}
