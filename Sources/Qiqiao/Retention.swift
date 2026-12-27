import Foundation
import Observation

private extension History {
  enum RestoreFailure: Error { case conflict, capacity }

  // Live recording can evict old items. Recovery must fit both histories in
  // full before publishing the result or scheduling the first write.
  func mergingSession(_ session: History) throws -> History {
    guard session.boards.isEmpty else { throw RestoreFailure.conflict }
    guard !session.entries.isEmpty else { return self }
    var byID = [UUID: Int]()
    var byContent = [ClipPayload: Int]()
    var remaining = Self.byteLimit
    for (index, item) in entries.enumerated().reversed() {
      byID[item.id] = index
      byContent[item.contentKey] = index
      remaining -= item.size
    }
    var merged = [Clip]()
    var matched = Set<Int>()
    var seen = Set<UUID>()
    var room = Self.capacity - entries.count
    for item in session.entries {
      guard seen.insert(item.id).inserted, item.boardID == nil else { throw RestoreFailure.conflict }
      if let index = byID[item.id] ?? byContent[item.contentKey] {
        let old = entries[index]
        guard old.contentKey == item.contentKey, old.size == item.size, matched.insert(index).inserted else {
          throw RestoreFailure.conflict
        }
        merged.append(Clip(
          id: old.id, created: item.created, parts: item.parts, title: item.title,
          source: item.source, size: item.size, nickname: old.nickname ?? item.nickname,
          pinned: old.pinned || item.pinned, boardID: old.boardID,
          explicitStar: old.starred || item.starred ? true : old.explicitStar))
      } else {
        guard room > 0, item.size <= remaining else { throw RestoreFailure.capacity }
        room -= 1
        remaining -= item.size
        merged.append(item)
      }
    }
    for (index, item) in entries.enumerated() where !matched.contains(index) { merged.append(item) }
    return History(entries: merged, boards: boards)
  }
}

@MainActor @Observable final class Retention {
  let kind: CollectionKind
  private let store: Vault
  private(set) var enabled = false
  private(set) var includesContent = false

  func includeContent(_ value: Bool, model: Model) {
    guard kind == .shelf, enabled, !busy, !locked, includesContent != value else { return }
    includesContent = value
    update(model)
  }
  private(set) var locked = false
  private(set) var conflict = false
  private(set) var error = ""
  private(set) var restoring = false
  private(set) var writing = false
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var pending: LibrarySnapshot?
  init(_ kind: CollectionKind, store: Vault? = nil) {
    self.kind = kind
    self.store = store ?? Vault(kind)
  }
  var busy: Bool { restoring || writing }
  #if DEBUG || PREVIEW_FIXTURES
    func previewConflict(_ active: Bool) {
      enabled = active
      includesContent = active && kind == .shelf
      conflict = active
      locked = active
      error = active ? Self.conflictMessage : ""
    }
  #endif
  private static let conflictMessage = "历史已变化，已暂停保存。请先备份本次记录，再重新载入"
  private func changed(_ model: Model, message: String = Retention.conflictMessage) {
    pending = nil
    conflict = true
    locked = true
    if kind == .history { model.clipMCP.invalidate(); model.record(false) }
    error = message
    model.say(error)
  }
  // A pending .new intake has no page ID to invalidate when the deck changes.
  private func installShelf(_ deck: ShelfDeck, in model: Model) {
    model.interruptShelfIntake("暂存架已重新载入，接收已取消，本批未加入")
    model.folderWatch.stop()
    model.deck = deck
  }

  @ObservationIgnored private var historyDefaults: UserDefaults?
  private static let sessionOnlyKey = "history.sessionOnly.v1"

  func restore(_ model: Model, replaceSession: Bool = false, historyPreferences: UserDefaults? = nil) {
    if kind == .history, let historyPreferences { historyDefaults = historyPreferences }
    guard !busy, !conflict || replaceSession else { return }
    if kind == .history { model.clipMCP.invalidate() }
    restoring = true
    task = Task {
      var refresh = false
      defer {
        restoring = false
        if locked && kind == .history { model.record(false) }
        if refresh { update(model) }
      }
      do {
        if let saved = try await store.load() {
          if kind == .history {
            let restored = History(entries: saved.clips, boards: saved.boards)
            let session = model.history
            model.history = try replaceSession ? restored : restored.mergingSession(session)
            refresh = !replaceSession && !session.entries.isEmpty
          } else {
            var deck = try ShelfDeck(restoring: saved)
            refresh = saved.refreshBookmarks
            if !replaceSession {
              guard model.deck.isDefaultPage, !model.deck.canReopen else {
                changed(model)
                return
              }
              if !model.shelf.urls.isEmpty {
                refresh = true
                deck.shelf.mergeSession(model.shelf)
              }
            }
            includesContent = saved.accesses.values.contains { $0.content != nil }
            installShelf(deck, in: model)
          }
          enabled = true
        } else if kind == .shelf {
          if replaceSession { installShelf(ShelfDeck(), in: model) }
          enabled = true
          includesContent = false
          refresh = !model.deck.isDefaultPage || !model.shelf.urls.isEmpty
        } else if !replaceSession, let historyDefaults {
          // No archive yet. Write only on the first change, including copies made during load.
          enabled = !historyDefaults.bool(forKey: Self.sessionOnlyKey)
          refresh = enabled && model.hasHistoryToExport
        } else if replaceSession {
          enabled = historyDefaults.map { !$0.bool(forKey: Self.sessionOnlyKey) } ?? false
          model.history = History()
        }
        // Explicit discard also ends drafts whose original survived in the other archive.
        // On load failure keep both the current history and the in-memory editor.
        if kind == .history && replaceSession { model.clipEditor = nil }
        conflict = false
        locked = false
        error = ""
      } catch History.RestoreFailure.capacity {
        locked = true
        model.record(false)
        error = "合并超出历史容量，原有记录未被覆盖。请先加密导出，确认备份后清理本次记录再重试"
        model.say(error)
      } catch History.RestoreFailure.conflict {
        changed(model, message: "历史记录或收藏板冲突，已暂停合并。请先保留本次内容，再重新载入")
      } catch StoreError.incompatible {
        locked = true
        error = kind.title + "来自更新的七巧，请使用新版打开。原有记录已保留"
        model.say(error)
      } catch {
        locked = true
        self.error = "无法读取" + kind.title + "，保留原有记录"
        model.say(self.error)
      }
    }
  }
  func update(_ model: Model) {
    guard enabled, !restoring, !locked else { return }
    pending =
      kind == .history
      ? LibrarySnapshot(clips: model.history.entries, boards: model.history.boards)
      : model.deck.snapshotForStorage(includingContent: includesContent)
    guard !writing else { return }
    writing = true
    task = Task {
      defer { writing = false }
      while let snapshot = pending {
        pending = nil
        do {
          try await store.save(snapshot)
          error = ""
        } catch StoreError.changed {
          changed(model)
          break
        } catch {
          self.error = kind == .shelf && !includesContent ? "保存失败，旧存档可能仍有内容，请重试" : kind.title + "未保存，请重试"
          if kind == .history { model.clipMCP.invalidate(); model.record(false) }
          model.say(self.error)
          break
        }
      }
    }
  }
  private(set) var merging = false
  func installHistory(_ history: History, model: Model) async -> Bool {
    guard kind == .history, !busy, !locked, error.isEmpty else { return false }
    guard enabled else { model.history = history; return true }
    let start = model.historyGeneration
    merging = true
    writing = true
    defer {
      merging = false
      writing = false
      if pending != nil { update(model) }
    }
    do {
      try await store.saveVerifiedHistory(LibrarySnapshot(clips: history.entries, boards: history.boards))
      // A concurrent change (for example expiry) has priority over an older preview.
      guard model.historyGeneration == start else { return false }
      model.history = history
      pending = nil
      return true
    } catch StoreError.changed {
      changed(model)
    } catch {
      model.say("合并未通过保存核对，请检查存储空间或重新载入")
    }
    return false
  }

  func enable(_ model: Model) {
    guard !busy, !locked else { return }
    if kind == .history { model.clipMCP.invalidate() }
    historyDefaults?.removeObject(forKey: Self.sessionOnlyKey)
    enabled = true
    update(model)
  }
  func disable(_ model: Model) {
    guard !busy, !locked else { return }
    if kind == .history { model.clipMCP.invalidate() }
    restoring = true
    task = Task {
      defer { restoring = false }
      do {
        try await store.remove()
        historyDefaults?.set(true, forKey: Self.sessionOnlyKey)
        pending = nil
        enabled = false
        includesContent = false
        error = ""
        model.say("已关闭保存，当前内容保留到退出")
      } catch StoreError.changed { changed(model) } catch {
        self.error = "无法移除本地存档"
        model.say(self.error)
      }
    }
  }
  func drain() async {
    await task?.value
    if writing { await task?.value }
  }
}

extension Model {
  var hasHistoryToExport: Bool { !history.entries.isEmpty || !history.boards.isEmpty }

  enum UnsavedStore: Hashable { case history, shelf, bar }
  var unsavedStores: Set<UnsavedStore> {
    var result = Set<UnsavedStore>()
    // Recovery can fail before local saving has been enabled for this session.
    if (historyStorage.locked && hasHistoryToExport) || (historyStorage.enabled && !historyStorage.error.isEmpty) {
      result.insert(.history)
    }
    if shelfStorage.enabled && !shelfStorage.error.isEmpty { result.insert(.shelf) }
    if catalog.barStorage.unsaved { result.insert(.bar) }
    return result
  }
  var needsSaveWarning: Bool { !unsavedStores.isEmpty }
}
