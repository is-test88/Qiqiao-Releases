import AppKit

// Only references to existing history. Explicit confirmation separates copying from pasting.
struct PasteQueue {
  private(set) var ids: [UUID] = []
  private(set) var completed: [UUID] = []
  private(set) var prepared: UUID?
  private var version: Int?
  private(set) var newestFirst = false
  private(set) var revision = UUID()

  mutating func enqueue(_ id: UUID) { enqueue(contentsOf: [id]) }
  mutating func enqueue(contentsOf additions: [UUID]) {
    guard !additions.isEmpty else { return }
    if newestFirst {
      invalidate()
      ids.insert(contentsOf: additions.reversed(), at: 0)
    } else {
      ids.append(contentsOf: additions)
    }
    revision = UUID()
  }

  // A palindrome or repeated head can hide an occurrence change.
  mutating func flip(expected: UUID) -> Bool {
    guard revision == expected, !ids.isEmpty else { return false }
    invalidate()
    ids.reverse()
    newestFirst.toggle()
    revision = UUID()
    return true
  }

  mutating func prepare(_ id: UUID, change: Int) {
    invalidate()
    guard ids.first == id else { return }
    prepared = id
    version = change
  }
  @discardableResult mutating func confirm(current: Int) -> Bool {
    defer { invalidate() }
    guard let first = ids.first, prepared == first, version == current else { return false }
    completed.append(ids.removeFirst())
    revision = UUID()
    return true
  }
  mutating func remove(at index: Int) {
    guard ids.indices.contains(index) else { return }
    if index == 0 { invalidate() }
    ids.remove(at: index)
    revision = UUID()
  }
  mutating func undo() {
    if let id = completed.popLast() {
      ids.insert(id, at: 0)
      revision = UUID()
      invalidate()
    }
  }
  mutating func reconcile(_ entries: [Clip]) {
    let keep = Set(entries.map(\.id))
    let count = ids.count
    ids.removeAll { !keep.contains($0) }
    if ids.count != count { revision = UUID() }
    completed.removeAll { !keep.contains($0) }
    if prepared != ids.first { invalidate() }
  }
  mutating func invalidate() {
    prepared = nil
    version = nil
  }
}
extension Model {
  func copyForPaste(_ item: Clip, format: PasteFormat = .automatic) -> Int? {
    #if PREVIEW_FIXTURES
      let board = fixtureCopyBoard ?? NSPasteboard.general
    #else
      let board = NSPasteboard.general
    #endif
    return writeForPaste(item, format: format, to: board)
  }

  func writeForPaste(_ item: Clip, format: PasteFormat, to board: NSPasteboard) -> Int? {
    pasteTask?.cancel()
    queue.invalidate()
    // The user's choice counts even if writing or pasting fails. Reorder
    // the existing record without resetting its age or changing its format.
    if let index = history.entries.firstIndex(where: ClipVersion(item).matches), index > 0 {
      var entries = history.entries
      let used = entries.remove(at: index)
      entries.insert(used, at: 0)
      history.entries = entries
    }
    guard let result = format.write(item, to: board, alwaysPlain: alwaysPlain) else {
      say(format == .plain ? "无法复制纯文本，请尝试原格式" : "复制失败或剪贴板已变化")
      return nil
    }
    markCopy(version: result.version)
    say(result.plain ? "已复制纯文本" : "已复制，可用 ⌘V 粘贴")
    return result.version
  }
  @discardableResult func copyOriginal(_ item: Clip) -> Bool {
    copyForPaste(item, format: .original) != nil
  }
  @discardableResult func plain(_ item: Clip) -> Bool {
    copyForPaste(item, format: .plain) != nil
  }
  func nextCopy(format: PasteFormat = .automatic) {
    queue.invalidate()
    guard let id = queue.ids.first, let clip = history.entries.first(where: { $0.id == id }),
      let version = copyForPaste(clip, format: format)
    else { return }
    queue.prepare(id, change: version)
  }
  func confirmNextPaste() {
    guard PasteTarget.sessionActive else {
      cancelPendingPaste()
      say("无法确认当前会话，已保留队列")
      return
    }
    if !queue.confirm(current: NSPasteboard.general.changeCount) {
      say("剪贴板已变化，队列已保留，请重新复制")
    }
  }
}
