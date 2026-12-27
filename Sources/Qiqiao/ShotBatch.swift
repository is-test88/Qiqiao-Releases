import AppKit
import ImageIO
import Observation

extension Shelf {
  func matchesShots(_ batch: Shelf) -> Bool {
    urls == batch.urls && missing.isEmpty && urls.allSatisfy {
      accesses[$0]?.isPromised == true && accesses[$0] === batch.accesses[$0]
    }
  }
}

/// The session holds only flattened PNGs. Keeping a scoped reference per item lets
/// an in-flight export, undo and a late drag receiver outlive the original shelf.
@MainActor @Observable final class ShotBatch {
  enum Phase: Equatable {
    case ready, selecting, editing, storing, interrupted, reviewing, hidden, ended
  }

  struct Ticket: Equatable {
    fileprivate let id = UUID()
    fileprivate let selection: UUID
    fileprivate let target: UUID?
  }

  enum Failure: String, LocalizedError {
    case unavailable = "暂存架暂不可用。仍可单张复制或另存。"
    case busy = "暂存架正在处理其他内容，请稍后重试。"
    case stale = "暂存架已切换，本张未加入。确认后可重试。"
    case changed = "原暂存架已关闭或内容已更改。"
    case full = "暂存架已满，请先关闭一个再重试。"
    case invalid = "无法读取本张安全成图，请重新截图。"
    case tooLarge = "本张超过暂存架的 128 MiB 上限。请复制或另存本张。"
    case write = "未能暂存本张，请检查磁盘空间。"
    case permission = "屏幕录制权限中断。允许后可继续。"
    var errorDescription: String? { rawValue }
  }

  private struct Entry: Sendable {
    let input: ShelfImageInput
    let access: ShelfAccess
  }

  @ObservationIgnored private(set) weak var model: Model?
  @ObservationIgnored let windows = ShotBatchWindows()
  @ObservationIgnored let deliveryReceipts = ShotBatchReceipts()
  @ObservationIgnored private var active: Ticket?
  @ObservationIgnored private var previous: [[Entry]] = []
  @ObservationIgnored private var following: [[Entry]] = []
  // A displaced page can still be reopened from the shelf's recently closed
  // list. Retain identity, not file contents, for an explicit "clear batch".
  private struct Reference {
    weak var access: ShelfAccess?
  }
  @ObservationIgnored private var displaced: [UUID: [URL: Reference]] = [:]
  private var items: [Entry] = []
  private(set) var target: UUID?
  private(set) var phase = Phase.ready
  private(set) var canUndo = false
  private(set) var canRedo = false
  private(set) var pending: Data?
  private(set) var issue: Failure?
  var message = ""
  var delivering = false
  @ObservationIgnored var suspended = false
  var panelSelection = ShotBatchPanelSelection()
  var files: [ShelfImageInput] { items.map(\.input) }
  var count: Int { items.count }
  var draftID: UUID? { active?.id }
  var hasWork: Bool {
    phase == .selecting || phase == .editing || phase == .storing || !items.isEmpty || pending != nil || canUndo
  }
  var accesses: [URL: ShelfAccess] { Self.shelf(items).accesses }
  init(_ model: Model) { self.model = model }

  private static func shelf(_ entries: [Entry]) -> Shelf {
    Shelf(urls: entries.map(\.input.url),
          accesses: Dictionary(uniqueKeysWithValues: entries.map { ($0.input.url, $0.access) }))
  }

  private func targetChanged(in model: Model) -> Bool {
    guard let target else { return false }
    guard let page = model.deck.pages.first(where: { $0.id == target }) else { return true }
    return !page.shelf.matchesShots(Self.shelf(items))
  }

  var needsReviewRecovery: Bool {
    guard phase == .reviewing, let model else { return false }
    return targetChanged(in: model)
  }

  /// The archive can be off while temporary shelves remain usable. Never turn on
  /// persistence or drag gestures, or rely on a different selected page.
  func availability(in model: Model) -> Failure? {
    if model.shelfArchiveBlocked { return .unavailable }
    if model.shelfStorage.restoring || model.reading.active
      || model.imageJob.active || model.contentTask != nil || model.editingShelfName
      || model.shelfActionRunner.busy || model.shelfTrash.busy { return .busy }
    if targetChanged(in: model) { return .changed }
    if target == nil && model.deck.pages.count >= ShelfDeck.maxPages { return .full }
    return nil
  }

  @discardableResult
  func begin() throws -> Ticket {
    guard let model, model.shotBatch === self, !model.terminationPending, !delivering,
      [.ready, .interrupted, .reviewing, .hidden].contains(phase)
    else { throw Failure.busy }
    if let failure = availability(in: model) { throw failure }
    let ticket = Ticket(selection: model.shelfSelectionRevision, target: target)
    active = ticket
    message = ""
    issue = nil
    phase = .selecting
    return ticket
  }

  private func validate(_ ticket: Ticket) throws -> Model {
    try Task.checkCancellation()
    guard active == ticket, let model, model.shotBatch === self, phase != .ended else {
      throw CancellationError()
    }
    if let failure = availability(in: model) { throw failure }
    guard ticket.selection == model.shelfSelectionRevision, ticket.target == target else {
      throw Failure.stale
    }
    return model
  }

  @concurrent private static func staged(_ safe: VerifiedShot) async throws -> Entry {
    guard safe.png.count <= 128 * 1024 * 1024 else { throw Failure.tooLarge }
    let shelf = try await Model.temporaryShot(safe)
    guard let url = shelf.urls.first, let access = shelf.accesses[url],
      let file = access.sealedShot else { throw Failure.write }
    // temporaryShot has compared every byte against the verified image.
    try file.verify()
    return Entry(input: file, access: access)
  }

  func receive(_ png: Data, ticket: Ticket) async throws {
    guard active == ticket, phase == .selecting || phase == .editing else { throw CancellationError() }
    let editor = phase == .editing
    phase = .storing
    do {
      // Even a cancelled write must leave a readable, private recovery image.
      // Let only this CPU-only validation finish independently of cancellation.
      // No file I/O is allowed before checking the ticket again.
      let safe: VerifiedShot
      do {
        safe = try await Task.detached(priority: .userInitiated) { try VerifiedShot(png) }.value
      } catch { throw Failure.invalid }
      guard active == ticket, phase == .storing else { throw CancellationError() }
      if !editor { pending = safe.png }
      _ = try validate(ticket)
      let next = try await Self.staged(safe)
      let model = try validate(ticket)
      let output = items + [next]
      let page = try model.deck.storeShots(Self.shelf(output), on: target, replacing: Self.shelf(items))
      target = page
      items = output
      pending = nil
      active = nil
      issue = nil
      message = ""
      phase = editor ? .editing : .ready
      // Editing the order and collecting another capture are independent.
      // Undoing a removal must never drop an image collected afterwards.
      for i in previous.indices { previous[i].append(next) }
      for i in following.indices { following[i].append(next) }
    } catch {
      guard active == ticket else { throw CancellationError() }
      let failure = (error as? Failure) ?? (error is CancellationError ? .stale : .write)
      if editor {
        phase = .editing
        // A retry from the editor is explicit and still targets the same page.
        if let model, failure == .stale { active = Ticket(selection: model.shelfSelectionRevision, target: target) }
      } else {
        if failure == .invalid { pending = nil }
        interrupt(failure)
      }
      throw failure
    }
  }

  func edit(_ ticket: Ticket) {
    guard phase == .selecting, active == ticket else { return }
    phase = .editing
  }

  func collectEdited(_ png: Data) async throws {
    guard phase == .editing, let active else { throw Failure.stale }
    try await receive(png, ticket: active)
  }

  func editorClosed() {
    guard phase == .editing else { return }
    active = nil
    phase = suspended ? .hidden : .ready
    showCounter()
  }

  func cancelSelection(_ ticket: Ticket) {
    guard active == ticket, phase == .selecting else { return }
    active = nil
    phase = suspended ? .hidden : .ready
  }

  func suspend() {
    suspended = true
    if delivering {
      windows.panel?.orderOut(nil)
      return
    }
    windows.hideAll()
    if phase == .ready || phase == .reviewing { phase = .hidden }
  }

  func interrupt(_ failure: Failure, detail: String? = nil) {
    guard phase != .ended else { return }
    active = nil
    phase = .interrupted
    issue = failure
    message = detail ?? failure.rawValue
  }

  func review() {
    guard !delivering, phase != .ended, active == nil, pending == nil else { return }
    phase = .reviewing
    issue = nil
    message = ""
  }

  func resumeRecovery() {
    guard phase == .hidden, pending != nil || issue != nil else { return }
    phase = .interrupted
  }

  func dismiss() {
    guard !delivering, ![.ended, .selecting, .editing, .storing].contains(phase) else { return }
    windows.hideAll()
    phase = .hidden
    if !hasWork { shutdown() }
  }

  func finishDrag(_ operation: NSDragOperation) {
    delivering = false
    message = operation == .copy
      ? "已拖出，本批截图已保留" : "未确认接收，图片已保留。可重新拖出或保存副本。"
  }

  /// Recovery is only entered by the user's explicit “恢复到新暂存架” action.
  func recoverPage() throws {
    let reviewing = phase == .reviewing
    guard let model, model.shotBatch === self, !model.terminationPending, !delivering,
      let target, (reviewing || (phase == .interrupted && issue == .changed))
    else { throw Failure.stale }
    if let failure = availability(in: model) {
      guard failure == .changed else { throw failure }
      guard model.deck.pages.count < ShelfDeck.maxPages else { throw Failure.full }
      for file in files { try file.verify() }
      let current = Self.shelf(items)
      let replacement = try model.deck.storeShots(current, on: nil, replacing: Shelf())
      displaced[target] = current.accesses.mapValues { Reference(access: $0) }
      self.target = replacement
    } else if reviewing {
      // The original page may have been reopened since the button appeared.
      throw Failure.stale
    }
    issue = nil
    phase = reviewing ? .reviewing : .ready
    message = reviewing ? "已恢复到新暂存架" : ""
  }

  // A reorder can reference the same removed shot in many snapshots. Only
  // count unique shots that switching batches would make impossible to undo.
  var removedShots: Set<URL> {
    guard canUndo else { return [] }
    var removed = Set<URL>()
    for snapshot in previous {
      for entry in snapshot { removed.insert(entry.input.url) }
    }
    removed.subtract(items.map(\.input.url))
    return removed
  }

  private func clearHistory() {
    previous.removeAll()
    following.removeAll()
    canUndo = false
    canRedo = false
  }

  @discardableResult private func apply(_ next: [Entry]) -> Bool {
    guard phase == .reviewing, !delivering, let model, let target else { return false }
    if let failure = availability(in: model) {
      message = failure.rawValue
      return false
    }
    do {
      _ = try model.deck.storeShots(Self.shelf(next), on: target, replacing: Self.shelf(items))
      items = next
      if next.isEmpty { deliveryReceipts.clear() }
      message = ""
      return true
    } catch { message = Failure.changed.rawValue; return false }
  }

  @discardableResult private func change(_ next: [Entry]) -> Bool {
    let old = items
    guard apply(next) else { return false }
    previous.append(old)
    if previous.count > 30 { previous.removeFirst() }
    following.removeAll()
    canUndo = true
    canRedo = false
    return true
  }

  func move(_ url: URL, to index: Int) {
    guard let old = items.firstIndex(where: { $0.input.url == url }),
      items.indices.contains(index), old != index else { return }
    var next = items
    next.insert(next.remove(at: old), at: index)
    change(next)
  }

  func reverse() {
    if items.count > 1 { change(Array(items.reversed())) }
  }

  func remove(_ url: URL) {
    guard let index = items.firstIndex(where: { $0.input.url == url }) else { return }
    var next = items
    next.remove(at: index)
    if change(next) { message = "已移除截图，可按 ⌘Z 撤销" }
  }

  func undo() {
    let current = items
    guard let last = previous.last, apply(last) else { return }
    previous.removeLast()
    following.append(current)
    canUndo = !previous.isEmpty
    canRedo = true
  }

  func redo() {
    let current = items
    guard let next = following.last, apply(next) else { return }
    following.removeLast()
    previous.append(current)
    canUndo = true
    canRedo = !following.isEmpty
  }

  func discardPending() {
    guard phase == .interrupted else { return }
    pending = nil
    issue = nil
    message = ""
    phase = .ready
  }

  func shutdown(discard: Bool = false) {
    phase = .ended
    active = nil
    windows.hideAll()
    if let model, model.shotBatch === self {
      if discard {
        var deck = model.deck
        if let target { deck.discardShots(on: target, matching: Self.shelf(items)) }
        for (id, old) in displaced {
          let live = old.compactMapValues(\.access)
          guard !live.isEmpty else { continue }
          deck.discardShots(on: id, matching: Shelf(urls: Array(live.keys), accesses: live))
        }
        model.deck = deck
      }
      model.shotBatch = nil
    }
    items.removeAll()
    deliveryReceipts.clear()
    displaced.removeAll()
    pending = nil
    clearHistory()
  }
}
