import SwiftUI

// A shortcut can be used while the workspace has a draft, a filter or another module open.
@MainActor final class ClipPicker: NSObject, NSWindowDelegate {
  private var panel: PickerPanel?
  private var reader: NSPanel?

  static func previewFrame(_ item: Clip, above base: CGRect, in screen: CGRect) -> CGRect {
    let size = readingSize(item, in: screen.size)
    let y = base.maxY + 8
    return CGRect(x: screen.midX - size.width / 2, y: y, width: size.width,
                  height: max(0, min(size.height, screen.maxY - y - 8)))
  }

  private func hideReader() {
    guard let reader else { return }
    reader.parent?.removeChildWindow(reader)
    reader.orderOut(nil)
    reader.contentView = nil
    self.reader = nil
  }

  private func showReader(_ session: PickerSession, above window: NSPanel, frame: CGRect) {
    if let reader {
      if reader.frame != frame { reader.setFrame(frame, display: true) }
      return
    }
    let child = ReadingPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
    child.isOpaque = false
    child.backgroundColor = .clear
    child.hidesOnDeactivate = false
    child.sharingType = .none
    child.level = window.level
    child.collectionBehavior = [.fullScreenAuxiliary, .transient]
    let host = NSHostingView(rootView: PickerReading(session: session))
    host.sizingOptions = []
    child.contentView = host
    reader = child
    window.addChildWindow(child, ordered: .above)
    child.orderFront(nil)
  }

  var selection: Clip? {
    guard let session = panel?.session, session.active, session.destination == nil, session.work == nil, session.draft == nil, session.batch == nil,
      session.pendingUnpin == nil, !session.model.historyStorage.restoring
    else { return nil }
    let rows = session.rows
    guard rows.indices.contains(session.index), !rows[session.index].expired(at: Date()) else {
      return nil
    }
    return rows[session.index]
  }
  var visible: Bool { panel?.isVisible == true && panel?.isOnActiveSpace == true }

  func toggleOff() -> Bool {
    guard visible, let panel, panel.isKeyWindow, panel.occlusionState.contains(.visible) else { return false }
    dismiss()
    return true
  }

  // Size once per opening. Group and search results must never move the toolbar.
  static func panelSize(_ entries: some Collection<Clip>, in screen: CGSize) -> CGSize {
    let count = min(7, max(3, entries.count))
    let width = min(screen.width - 16, CGFloat(count * 210 + 22))
    let rich = entries.prefix(count).contains {
      $0.nickname != nil || $0.title.count > 36 || $0.title.prefix(40).contains("\n")
        || ClipKind.image.includes($0)
    }
    let height: CGFloat = rich ? 214 : 178
    return CGSize(width: width, height: min(screen.height - 16, height))
  }

  static func readingSize(_ item: Clip, in screen: CGSize) -> CGSize {
    let image = ClipImage.supports(item)
    let width = min(screen.width - 16, image ? 920 : 700)
    let height: CGFloat
    if image || item.parts.count > 1 || item.sheetBlocks != nil {
      height = 640
    } else if let bytes = item.parts.first?[NSPasteboard.PasteboardType.string.rawValue] {
      let sample = String(decoding: bytes.prefix(4096), as: UTF8.self)
      let bounds = (sample as NSString).boundingRect(
        with: CGSize(width: max(1, width - 80), height: 620), options: [.usesLineFragmentOrigin, .usesFontLeading],
        attributes: [.font: NSFont.systemFont(ofSize: 16)], context: nil)
      height = min(680, max(164, ceil(bounds.height * 1.25) + 104))
    } else { height = 220 }
    return CGSize(width: width, height: min(screen.height - 16, height))
  }

  func present(_ model: Model, target: PasteTarget?, settings: (() -> Void)? = nil) {
    dismiss()
    let screen =
      NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    guard let frame = screen?.visibleFrame else { return }
    let size = Self.panelSize(model.history.entries, in: frame.size)
    let window = PickerPanel(
      contentRect: CGRect(origin: .zero, size: size),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let session = PickerSession(model: model, target: target) { [weak self, weak window] in
      if let self, self.panel === window { self.dismiss() }
    }
    window.hidesOnDeactivate = false
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.level = .floating
    window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    window.sharingType = .none
    let host = NSHostingView(rootView: PickerList(session: session))
    host.sizingOptions = []
    window.contentView = host
    session.settings = settings
    var manualHeight: CGFloat?
    func place(_ window: NSWindow, expanded: Bool) {
      let width = expanded ? min(frame.width - 16, max(size.width, 980)) : size.width
      let height = expanded ? min(frame.height - 16, 780) : max(size.height, manualHeight ?? 0)
      let rect = CGRect(x: frame.midX - width / 2, y: frame.minY + 8, width: width, height: height)
      if window.frame != rect { window.setFrame(rect, display: true) }
    }
    session.adjustHeight = { [weak window] in
      guard let window else { return }
      manualHeight = min(frame.height - 16, NSEvent.mouseLocation.y - frame.minY - 8)
      place(window, expanded: false)
    }
    session.resizePreview = { [weak self, weak window, weak session] expanded in
      guard let self, let window, let session, self.panel === window else { return }
      if let item = session.readingItem {
        // Temporarily make room only if the user stretched history almost to the top.
        let limit = max(size.height, frame.height - 24 - 164)
        if window.frame.height > limit {
          window.setFrame(CGRect(origin: window.frame.origin, size: CGSize(width: size.width, height: limit)), display: true)
        }
        self.showReader(session, above: window, frame: Self.previewFrame(item, above: window.frame, in: frame))
      } else {
        self.hideReader()
        place(window, expanded: expanded)
      }
    }
    window.setFrameOrigin(CGPoint(x: frame.midX - size.width / 2, y: frame.minY + 8))
    window.delegate = self
    window.session = session
    panel = window
    window.makeKeyAndOrderFront(nil)
    DispatchQueue.main.async { [weak window] in window?.focusSearch() }
  }

  func windowDidResignKey(_ notification: Notification) {
    guard let window = notification.object as? PickerPanel, window === panel else { return }
    // Field editor / input method transitions may reclaim key status during this event.
    DispatchQueue.main.async { [weak self, weak window] in
      guard let self, let window, self.panel === window, !window.isKeyWindow,
        window.session?.work == nil else { return }
      self.dismiss()
    }
  }

  func dismiss() {
    guard let window = panel else { return }
    hideReader()
    panel = nil
    window.session?.active = false
    window.session = nil
    window.delegate = nil
    window.orderOut(nil)
    window.contentView = nil
  }
}

final class PickerPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  var session: PickerSession?

  // FocusState can turn true before AppKit installs the field editor.
  func focusSearch() {
    guard isKeyWindow, let session, session.canSearch, let contentView else { return }
    session.searchFocus = true
    guard !(firstResponder is NSTextView) else { return }
    contentView.layoutSubtreeIfNeeded()
    func field(in view: NSView) -> NSTextField? {
      if let text = view as? NSTextField, text.isEditable { return text }
      for child in view.subviews {
        if let text = field(in: child) { return text }
      }
      return nil
    }
    if let search = field(in: contentView) { makeFirstResponder(search) }
  }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, let session, session.canSearch,
       !(firstResponder is NSTextView), event.modifierFlags.intersection([.command, .control]).isEmpty,
       let scalar = event.characters?.unicodeScalars.first, CharacterSet.alphanumerics.contains(scalar) {
      focusSearch()
    }
    if event.type == .keyDown, let session,
      (firstResponder as? NSTextView)?.hasMarkedText() != true,
      session.handle(event)
    {
      if session.canSearch, event.modifierFlags.contains(.command),
         event.charactersIgnoringModifiers?.lowercased() == "f" { focusSearch() }
      return
    }
    super.sendEvent(event)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
      let editor = firstResponder as? NSTextView
    else { return super.performKeyEquivalent(with: event) }
    if let session, session.destination == nil, session.work == nil, session.draft == nil, session.batch == nil, session.query.isEmpty,
      !editor.hasMarkedText(), ["a", "c"].contains(event.charactersIgnoringModifiers ?? ""),
      session.handle(event) { return true }
    switch event.charactersIgnoringModifiers {
    case "a": editor.selectAll(nil)
    case "v": editor.paste(nil)
    case "c": editor.copy(nil)
    case "x": editor.cut(nil)
    case "w": session?.close()
    default: return super.performKeyEquivalent(with: event)
    }
    return true
  }
}

@MainActor @Observable final class PickerSession {
  let model: Model
  let target: PasteTarget?
  private let copy: (Clip, PasteFormat) -> Int?
  let close: () -> Void
  var active = true
  var destination: PickerDestination? { didSet { resizeForContent() } }
  func chooseDestination() {
    guard active, canOrganize, rows.indices.contains(index), pendingUnpin == nil else { return }
    destination = PickerDestination(item: ClipVersion(rows[index]), generation: model.historyGeneration)
  }
  func fileSelected(in board: ClipBoard) {
    guard let destination else { return }
    defer { self.destination = nil }
    guard destination.generation == model.historyGeneration, model.history.boards.contains(board),
      rows.indices.contains(index), destination.item.matches(rows[index])
    else { message = "记录或分组已变化，请重新选择"; return }
    organize(rows[index], .move(board.id))
  }
  // Only retain identities for this presentation, never clipboard payloads.
  private enum Scope: Hashable {
    case pinned, starred, board(UUID)
    init?(_ filter: ClipFilter) {
      if let id = filter.boardID { self = .board(id) }
      else if filter.starred { self = .starred }
      else if filter.pinned { self = .pinned }
      else { return nil }
    }
  }
  @ObservationIgnored private var positions: [Scope: ClipVersion] = [:]
  var query = "" { didSet { if oldValue != query { preview = nil; positions.removeAll() } } }
  var filter = ClipFilter() { didSet { if oldValue != filter { preview = nil } } }
  @ObservationIgnored var dragging: ClipVersion?
  var batch: ClipBatch? { didSet { resizeForContent() } }
  var rangeAnchor: UUID?
  var rangeEnd: UUID?
  func click(_ item: Clip, useImmediately: Bool = false) {
    let current = rows
    guard let i = current.firstIndex(where: ClipVersion(item).matches) else { return }
    let flags = NSApp.currentEvent?.modifierFlags.intersection([.command, .shift]) ?? []
    if !flags.isEmpty, canOrganize, current.indices.contains(index) {
      var selection = ClipBatch()
      if flags.contains(.shift) {
        selection.selectAll(current[min(i, index)...max(i, index)])
      } else {
        selection.toggle(current[index])
        if i != index { selection.toggle(current[i]) }
      }
      rangeAnchor = current[index].id
      rangeEnd = current[i].id
      preview = nil
      batch = selection
    } else if useImmediately { use(i, expected: ClipVersion(item)) }
    else { select(item, previewing: preview != nil) }
  }

  func pasteBatch(_ item: Clip) {
    guard canOrganize, batch != nil, let target, let version = copy(item, .original) else { return }
    active = false
    close()
    model.sendCopiedVersion(version, to: target)
  }

  func startBatch(all: Bool) {
    guard canOrganize, !rows.isEmpty else { return }
    rangeAnchor = nil
    rangeEnd = nil
    var initial = ClipBatch()
    if all {
      initial.selectAll(rows)
    } else if rows.indices.contains(index) {
      initial.toggle(rows[index])
    }
    preview = nil
    batch = initial
  }
  var renaming: CardRename? {
    if case .rename(let draft) = work { return draft }
    return nil
  }
  var work: PickerWork? {
    didSet {
      if work != nil { preview = nil }
      resizeForContent()
    }
  }
  var draft: BoardDraft?
  var boardError = ""
  var pendingUnpin: ClipVersion?
  var cards = true
  var canSearch: Bool {
    active && destination == nil && work == nil && draft == nil && batch == nil && pendingUnpin == nil
  }
  var searchFocus = false { didSet { if !searchFocus { requestedSearch = false } } }
  private var requestedSearch = false
  var canOrganize: Bool {
    active && !model.historyStorage.restoring && !model.historyStorage.locked
      && !model.clipMigration.busy
  }

  func select(_ item: Clip, previewing: Bool = false) {
    guard active,
      let i = page?.index(of: ClipVersion(item), for: request, entries: model.history.entries)
    else { return }
    index = i
    selected = item.id
    preview = previewing ? ClipVersion(item) : nil
  }

  func scope(_ id: UUID? = nil, pinned: Bool = false, starred: Bool = false) {
    var next = filter
    next.boardID = id
    next.pinned = pinned
    next.starred = starred
    if id == nil, !pinned, !starred, filter == next, let first = rows.first { select(first) }
    filter = next
    preview = nil
  }

  @discardableResult
  func organize(_ item: Clip, _ action: ClipBatch.Action) -> Bool {
    guard canOrganize, pendingUnpin == nil else {
      message = "暂时无法修改，请检查历史存档"
      return false
    }
    var batch = ClipBatch()
    batch.toggle(item)
    do {
      let selection = try batch.resolve(in: model.history, visible: rows)
      var next = model.history
      if try selection.apply(action, to: &next) > 0 {
        guard let before = model.history.entries.first(where: ClipVersion(item).matches) else { return false }
        model.history = next
        rememberOrganization([before])
        if case .move(let id) = action {
          let name = model.history.boards.first { $0.id == id }?.name
          message = name.map { "已移入「" + $0 + "」" } ?? "已移出分组并加星标"
        } else if case .star(let value) = action {
          message = value ? "已加星标" : "已取消星标"
        } else {
          message = item.pinned ? "已取消固定" : "已固定"
        }
      }
      return true
    } catch ClipBatch.Failure.expiredFavorite {
      pendingUnpin = ClipVersion(item)
    } catch { message = "记录或分组已变化，请重新选择" }
    return false
  }

  private struct PriorOrganization {
    let stamp: ClipVersion
    let pinned: Bool
    let explicitStar: Bool?
    let board: UUID?
    let name: String?
  }
  private var feedbackGeneration: Int?
  private var undoMark: (Int, [PriorOrganization])?
  func rememberOrganization(_ items: [Clip]) {
    undoMark = (model.historyGeneration, items.map {
      PriorOrganization(stamp: ClipVersion($0), pinned: $0.pinned, explicitStar: $0.explicitStar, board: $0.boardID, name: $0.nickname)
    })
  }

  var canUndoOrganization: Bool {
    canOrganize && undoMark?.0 == model.historyGeneration
  }

  func undoOrganization() {
    guard canOrganize, let (generation, changes) = undoMark,
      generation == model.historyGeneration, !changes.isEmpty
    else { message = "没有可撤销的整理操作"; return }
    var next = model.history
    let positions = Dictionary(uniqueKeysWithValues: next.entries.enumerated().map { ($1.id, $0) })
    for change in changes {
      guard let i = positions[change.stamp.id], change.stamp.matches(next.entries[i]),
        change.pinned || next.entries[i].ordinaryDeadline > Date()
      else { message = "记录已过期，无法撤销"; return }
      next.entries[i].pinned = change.pinned
      next.entries[i].boardID = change.board
      next.entries[i].explicitStar = change.explicitStar
      next.entries[i].nickname = change.name
    }
    undoMark = nil
    model.history = next
    feedbackGeneration = model.historyGeneration
    message = "已撤销整理"
  }

  func drop(on board: UUID?) -> Bool {
    guard let dragging, let item = rows.first(where: dragging.matches) else { return false }
    return organize(item, board.map(ClipBatch.Action.move) ?? .star(true))
  }

  func confirmUnpin() {
    defer { pendingUnpin = nil }
    guard canOrganize, let version = pendingUnpin, let item = rows.first(where: version.matches),
      item.pinned, item.ordinaryDeadline <= Date()
    else { return }
    model.history.entries.removeAll { version.matches($0) }
  }

  func beginBoard(_ board: ClipBoard? = nil, item: Clip? = nil) {
    guard canOrganize, pendingUnpin == nil else {
      message = "暂时无法修改，请检查历史存档"
      return
    }
    guard draft == nil, batch == nil, work == nil else { return }
    preview = nil
    boardError = ""
    let position = model.history.boards.firstIndex { $0.id == board?.id }
    if board != nil && position == nil { return }
    draft = BoardDraft(board: board, item: item, position: position ?? 0)
  }

  func saveInlineBoard(_ current: BoardDraft) {
    guard canOrganize, draft === current,
      current.board.map({ model.history.boards.contains($0) }) ?? true,
      current.item.map({ model.history.entries.contains(where: ClipVersion($0).matches) }) ?? true
    else { boardError = "内容已变化，请重新选择"; return }
    if let error = current.save(in: model) { boardError = error; return }
    draft = nil
    if current.board == nil {
      filter = ClipFilter(boardID: current.id)
      query = ""
    }
  }

  func copyItem(_ item: Clip) {
    guard let i = page?.index(of: ClipVersion(item), for: request, entries: model.history.entries)
    else { return }
    use(i, expected: ClipVersion(item), copyOnly: true)
  }
  @ObservationIgnored var settings: (() -> Void)?
  @ObservationIgnored var adjustHeight: (() -> Void)?
  private func resizeForContent() {
    resizePreview?(preview != nil || (work != nil && renaming == nil) || batch != nil || destination != nil)
  }
  @ObservationIgnored var resizePreview: ((Bool) -> Void)?
  var preview: ClipVersion? {
    didSet { if preview != oldValue { resizeForContent() } }
  }
  var readingItem: Clip? {
    guard active, let preview, work == nil, draft == nil, batch == nil, destination == nil else { return nil }
    let current = rows
    guard current.indices.contains(index), preview.matches(current[index]) else { return nil }
    return current[index]
  }
  func togglePreview() {
    if preview != nil {
      preview = nil
    } else if rows.indices.contains(index) {
      preview = ClipVersion(rows[index])
    }
  }
  var message = ""
  private(set) var page: ClipPage?
  private(set) var index = 0
  var selected: UUID?

  init(
    model: Model, target: PasteTarget?, copy: ((Clip, PasteFormat) -> Int?)? = nil,
    close: @escaping () -> Void
  ) {
    self.copy = copy ?? { model.copyForPaste($0, format: $1) }
    self.model = model
    self.target = target
    self.close = close
  }

  var request: ClipRequest {
    ClipRequest(generation: model.historyGeneration, text: query, criteria: filter)
  }
  var rows: ClipRows { page?.rows(for: request, entries: model.history.entries) ?? ClipRows() }

  func refresh(_ key: ClipRequest) async {
    guard key == request, active else { return }
    let result = await model.clipSearch.page(key, entries: model.history.entries)
    guard active, !Task.isCancelled, key == request else { return }
    let previous = page?.request
    let sameSearch = previous?.text == key.text
      && previous?.criteria.kind == key.criteria.kind
      && previous?.criteria.source == key.criteria.source
      && previous?.criteria.age == key.criteria.age
    let changedScope = previous?.criteria != key.criteria
    if !sameSearch { positions.removeAll() }
    if sameSearch, changedScope, let previous, let old = Scope(previous.criteria),
       previous.generation == key.generation, let page {
      let oldRows = page.rows(for: previous, entries: model.history.entries)
      if oldRows.indices.contains(index) { positions[old] = ClipVersion(oldRows[index]) }
    }
    let wasReading = preview != nil
    // The search index groups favorites first for management. Reuse its
    // offsets in history order so a large collection cannot bury new copies.
    if let result, !key.criteria.pinned, !key.criteria.starred, key.criteria.boardID == nil {
      page = ClipPage(
        request: key, offsets: result.offsets.sorted(), removable: result.removable,
        sources: result.sources)
    } else {
      page = result
    }
    let current = rows
    if let draft = renaming, !current.contains(where: ClipVersion(draft.source).matches) {
      work = nil
      feedbackGeneration = model.historyGeneration
      message = "原记录已变化，未重命名"
    }
    if changedScope || !sameSearch {
      let saved = Scope(key.criteria).flatMap { positions[$0] }
      index = saved.flatMap { stamp in current.firstIndex(where: stamp.matches) } ?? 0
    } else {
      let neighbor = max(0, min(index, current.count - 1))
      index = selected.flatMap { id in current.firstIndex { $0.id == id } } ?? neighbor
    }
    selected = current.indices.contains(index) ? current[index].id : nil
    if wasReading {
      if current.isEmpty || changedScope || !sameSearch { preview = nil }
      else if preview?.matches(current[index]) != true {
        // Follow a neighbor only for a local filing action, never an unrelated replacement.
        preview = canUndoOrganization && undoMark?.1.contains(where: { $0.stamp == preview }) == true
          ? ClipVersion(current[index]) : nil
      }
    }
    if changedScope || !sameSearch || (!canUndoOrganization && feedbackGeneration != key.generation) {
      message = ""
    }
  }

  func handle(_ event: NSEvent) -> Bool {
    guard active else { return false }
    let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
    if let destination {
      guard flags.isEmpty else { return false }
      switch event.keyCode {
      case 53: self.destination = nil
      case 125, 126:
        destination.step(event.keyCode == 125 ? 1 : -1, in: model.history.boards)
      case 36, 76:
        if !event.isARepeat, let board = destination.current(in: model.history.boards) { fileSelected(in: board) }
      default: return false
      }
      return true
    }
    if pendingUnpin != nil {
      if event.keyCode == 53 { pendingUnpin = nil }
      return true
    }
    if work != nil {
      if event.keyCode == 53 { work = nil; return true }
      return false
    }
    if draft != nil || batch != nil {
      if event.keyCode == 53 {
        if draft != nil { draft = nil } else { batch = nil }
        return true
      }
      return false
    }
    if flags == .control, event.keyCode == 5 {
      if !event.isARepeat { chooseDestination() }
      return true
    }
    if flags == .command {
      switch event.charactersIgnoringModifiers?.lowercased() {
      case "a" where !searchFocus || query.isEmpty:
        startBatch(all: true)
        return true
      case ",":
        if let settings { close(); settings() }
        return true
      case "z" where !searchFocus || query.isEmpty:
        undoOrganization()
        return true
      case "o":
        if !event.isARepeat, rows.indices.contains(index) { openItem(rows[index]) }
        return true
      case "t":
        if model.recording { model.setRecording(false); message = "已暂停记录" }
        return true
      case "e", "n", "r":
        if !event.isARepeat { beginWork(event.charactersIgnoringModifiers?.lowercased() ?? "") }
        return true
      case "f":
        if !event.isARepeat {
          preview = nil
          if requestedSearch && searchFocus {
            requestedSearch = false
            work = .filters
          } else {
            requestedSearch = true
            searchFocus = true
          }
        }
        return true
      case "p":
        if !event.isARepeat, rows.indices.contains(index) {
          let item = rows[index]
          organize(item, .star(!item.starred))
        }
        return true
      case "c" where !searchFocus || query.isEmpty:
        if !event.isARepeat { use(index, copyOnly: true) }
        return true
      default: break
      }
    }
    switch event.keyCode {
    case 51, 117:
      guard flags.isEmpty, !searchFocus || query.isEmpty, preview == nil else { return false }
      if !event.isARepeat { beginWork("delete") }
    case 48 where flags.isEmpty: searchFocus.toggle()
    case 53 where flags.isEmpty:
      if preview != nil { preview = nil }
      else if !query.isEmpty { query = ""; searchFocus = true }
      else { close() }
    case 49 where (flags.isEmpty && (query.isEmpty || preview != nil)):
      if !event.isARepeat { togglePreview() }
    case 123, 124:
      if flags == .shift, canOrganize, preview == nil, query.isEmpty || !searchFocus {
        let current = rows
        guard let end = ClipNavigation.index(index, step: event.keyCode == 123 ? -1 : 1, count: current.count)
        else { return true }
        rangeAnchor = current[index].id
        rangeEnd = current[end].id
        var selection = ClipBatch()
        selection.selectAll(current[min(index, end)...max(index, end)])
        batch = selection
        return true
      }
      if flags.isEmpty && (query.isEmpty || !searchFocus) {
        let current = rows
        if let next = ClipNavigation.index(
          index, step: event.keyCode == 123 ? -1 : 1, count: current.count)
        {
          select(current[next], previewing: preview != nil)
        }
        return true
      }
      guard flags == .command, query.isEmpty || !searchFocus else { return false }
      if !event.isARepeat {
        filter.stepBoard(model.history.boards, by: event.keyCode == 123 ? -1 : 1)
      }
    case 125, 126:
      if flags == .command, !rows.isEmpty {
        index = event.keyCode == 125 ? rows.count - 1 : 0
        selected = rows[index].id
        if preview != nil { preview = ClipVersion(rows[index]) }
        return true
      }
      guard flags.isEmpty else { return false }
      let current = rows
      if let next = ClipNavigation.index(
        index, step: event.keyCode == 125 ? 1 : -1, count: current.count)
      {
        index = next
        selected = current[next].id
        if preview != nil { preview = ClipVersion(current[next]) }
      }
    case 36, 76:
      if flags == .command {
        guard !event.isARepeat, !model.historyStorage.restoring, rows.indices.contains(index),
          !rows[index].expired(at: Date())
        else { return true }
        model.queue.enqueue(rows[index].id)
        message = "已加入队列 · 待粘贴 " + String(model.queue.ids.count) + " 项"
        if preview == nil && rows.indices.contains(index + 1) {
          index += 1
          selected = rows[index].id
        }
        return true
      }
      guard flags.isEmpty || flags == .shift else { return false }
      if !event.isARepeat { use(index, plain: flags == .shift) }
    default:
      guard flags == .command || flags == [.shift, .command],
        let text = event.charactersIgnoringModifiers, text.count == 1, let character = text.first,
        let key = ClipPanelKey.resolve(
          KeyEquivalent(character),
          modifiers: flags == .command ? .command : [.shift, .command], repeating: event.isARepeat,
          quick: true)
      else { return false }
      switch key {
      case .newBoard: beginBoard()
      case .quick(let n, let plain): use(n - 1, plain: plain)
      case .stepBoard(let step): filter.stepBoard(model.history.boards, by: step)
      case .board(0):
        filter.boardID = nil
        filter.pinned = false
        filter.starred = false
      default: return false
      }
    }
    return true
  }

  func use(
    _ position: Int, expected: ClipVersion? = nil, plain: Bool = false, copyOnly: Bool = false
  ) {
    let current = rows
    guard active, work == nil, pendingUnpin == nil, draft == nil, batch == nil, !model.historyStorage.restoring,
      current.indices.contains(position),
      !current[position].expired(at: Date()), expected?.matches(current[position]) != false
    else { return }
    selected = current[position].id
    guard let version = copy(current[position], plain ? .plain : .automatic)
    else {
      feedbackGeneration = model.historyGeneration
      message = model.note
      return
    }
    active = false
    close()
    if !copyOnly, let target { model.sendCopiedVersion(version, to: target) }
  }
}

// Keep all keyboard events with the history window, including after a preview click.
private final class ReadingPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

struct PickerReading: View {
  let session: PickerSession
  var body: some View {
    if let item = session.readingItem, let preview = session.preview {
      ClipPreviewView(
        item: item, navigation: session, groupName: session.model.history.boards.first { $0.id == item.boardID }?.name,
        close: { session.preview = nil },
        copy: { session.use(session.index, expected: preview, copyOnly: true) },
        paste: session.target == nil ? nil : { session.use(session.index, expected: preview, plain: $0 == .plain) })
        .padding(10).menuBarGlass()
    }
  }
}

struct PickerList: View {
  @Bindable var session: PickerSession
  @FocusState private var searching: Bool
  @State private var compact = false

  var body: some View {
    let request = session.request
    let rows = session.rows
    VStack(spacing: 8) {
      if let work = session.work, session.renaming == nil {
        switch work {
        case .rich(let item, let bytes): PickerRichText(session: session, source: item, bytes: bytes)
        case .remove(let item, let generation):
          PickerRemoval(session: session, item: item, generation: generation)
        case .filters: PickerFilterForm(session: session)
        case .exchange: ClipExchangeView(session: session)
        case .create: PickerEntryForm(session: session)
        case .rename: EmptyView() // Rendered inline in the selected card or row.
        case .edit(let editor):
          switch editor {
          case .text(let copy):
            @Bindable var copy = copy
            ClipDraftView(model: session.model, draft: $copy.edits, session: copy) { session.work = nil }
              .frame(maxWidth: 960)
          case .image(let copy):
            @Bindable var copy = copy
            ClipImageView(model: session.model, item: copy.source, close: { session.work = nil },
              edits: $copy.edits).frame(maxWidth: 960)
          case .board: EmptyView()
          }
        }
      } else if let batch = session.batch {
        let applyBatch: ((Clip) -> Void)? = session.target == nil ? nil : { clip in session.pasteBatch(clip) }
        ClipBatchView(
          model: session.model, rows: rows, request: request,
          ready: session.canOrganize && session.page?.request == request, initialSelection: batch, anchor: session.rangeAnchor, end: session.rangeEnd,
          organized: session.rememberOrganization, paste: applyBatch
        ) {
          session.batch = nil
        }.frame(maxWidth: 960)
        Text(session.model.note).font(.caption).lineLimit(1)
      } else {
        VStack(spacing: 0) {
          if session.model.historyStorage.restoring || session.page?.request != request {
            Spacer()
            ProgressView().controlSize(.small)
            Spacer()
          } else if rows.isEmpty {
            Spacer()
            if !session.query.isEmpty {
              Text("没有匹配的记录").font(.headline)
              Button("清除搜索") { session.query = ""; searching = true }.buttonStyle(PanelAction())
            } else if let id = session.filter.boardID, !session.model.history.entries.contains(where: { $0.boardID == id }) {
              Text("可从历史拖入卡片").foregroundStyle(Color.clayCaption)
            } else if session.filter.starred, !session.model.history.entries.contains(where: { $0.starred }) {
              Text("点卡片上的星星即可加星标").foregroundStyle(Color.clayCaption)
            } else if session.model.history.entries.isEmpty && !session.model.recording {
              Text("尚未记录剪贴板").font(.headline)
              Text("开启后，下一次复制的内容会出现在这里。").foregroundStyle(Color.clayCaption)
              Button("记录新复制") { session.model.setRecording(true) }.buttonStyle(PanelAction(primary: true))
            } else {
              Text(session.query.isEmpty && session.filter == ClipFilter() ? "还没有记录" : "没有匹配的记录")
              if session.filter != ClipFilter() { Button("清除筛选") { session.filter = ClipFilter() } }
            }
            Spacer()
          } else {
            ScrollViewReader { reader in
              if session.cards {
                ClayScroll(.horizontal, mapsVerticalWheel: true) {
                  LazyHStack(spacing: 12) {
                    ForEach(rows.indices, id: \.self) { i in
                      let item = rows[i]
                      ClipCard(
                        model: session.model, item: item, active: i == session.index,
                        select: { session.click(item) },
                        use: { session.use(i, expected: ClipVersion(item)) },
                        preview: { session.select(item, previewing: true) },
                        pin: { session.organize(item, .star(!item.starred)) },
                        shortcutNumber: i < 9 ? i + 1 : nil, picker: session
                      )
                      .contextMenu {
                        if session.renaming == nil {
                          Button("仅复制") { session.copyItem(item) }
                          if session.target != nil {
                            ClipPasteActions(item: item) {
                              session.use(i, expected: ClipVersion(item), plain: $0 == .plain)
                            }
                          }
                          Divider()
                          Button(item.starred ? "取消星标" : "加星标") {
                            session.organize(item, .star(!item.starred))
                          }
                          Menu("移到分组") { PickerDestinations(session: session, item: item) }
                          Button("预览") { session.select(item, previewing: true) }
                          Button("重命名…  ⌘R") { session.beginWork("r", item: item) }
                          Button("编辑副本…  ⌘E") { session.beginWork("e", item: item) }
                            .disabled(!ClipImage.supports(item) && !ClipDraft.supports(item) && !ClipKind.rich.includes(item))
                          if ClipKind.file.includes(item) || ClipKind.url.includes(item) {
                            Button(ClipKind.file.includes(item) ? "在访达显示  ⌘O" : "打开链接  ⌘O") {
                              session.openItem(item)
                            }
                          }
                          Button("删除记录…  ⌫", role: .destructive) { session.beginWork("delete", item: item) }
                            .disabled(item.pinned || !session.canOrganize)
                          Button("加入粘贴队列") {
                            if session.rows.contains(where: ClipVersion(item).matches) {
                              session.model.queue.enqueue(item.id)
                            }
                          }
                        }
                      }.id(i)
                    }
                  }.padding(.horizontal, 4).padding(.vertical, 3)
                }.onAppear { reader.scrollTo(session.index) }
                  .onChange(of: session.index) { _, i in reader.scrollTo(i) }
              } else {
                ScrollView {
                  LazyVStack(spacing: 3) {
                    ForEach(rows.indices, id: \.self) { i in
                      let clip = rows[i]
                      if let draft = session.renaming, draft.source.id == clip.id {
                        InlineCardName(session: session, draft: draft).padding(.horizontal, 8).frame(height: 36).id(i)
                      } else {
                        HStack(spacing: 2) {
                          Image(systemName: "line.3.horizontal").foregroundStyle(Color.clayDetail)
                            .frame(width: 22, height: 32)
                            .overlay(ClipDragHandle(model: session.model, item: clip, picker: session))
                            .accessibilityLabel("按原格式拖出").panelHint("拖到分组或其他应用")
                          Button {
                            session.organize(clip, .star(!clip.starred))
                          } label: {
                            Image(systemName: clip.starred ? "star.fill" : "star")
                          }.buttonStyle(.plain).panelHint(clip.starred ? "取消星标" : "加星标")
                          PickerBoardMenu(session: session, item: clip)
                          Button {
                            session.click(clip, useImmediately: true)
                          } label: {
                            HStack(spacing: 10) {
                              VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: clip.cardName).font(.caption.bold()).lineLimit(1).truncationMode(.middle)
                                Text(verbatim: clip.title).lineLimit(1).truncationMode(.middle)
                              }.help(clip.cardName + " · " + clip.source)
                              Spacer()
                              Text(i < 9 ? "⌘\(i + 1)" : "").monospacedDigit().frame(width: 28)
                            }.padding(.horizontal, 10).frame(height: 36)
                              .foregroundStyle(i == session.index ? Color.clayActionInk : Color.ink)
                              .background(
                                i == session.index ? Color.honey : Color.clear,
                                in: RoundedRectangle(cornerRadius: 9)
                              )
                              .contentShape(Rectangle())
                          }.buttonStyle(.plain).accessibilityAddTraits(
                            i == session.index ? .isSelected : [])
                        }.contextMenu {
                          Button("仅复制") { session.copyItem(clip) }
                          if session.target != nil {
                            ClipPasteActions(item: clip) {
                              session.use(i, expected: ClipVersion(clip), plain: $0 == .plain)
                            }
                          }
                          Divider()
                          Button("预览") { session.select(clip, previewing: true) }
                          Button("重命名…  ⌘R") { session.beginWork("r", item: clip) }
                          Button("编辑副本…  ⌘E") { session.beginWork("e", item: clip) }
                          Button("加入粘贴队列") {
                            if session.rows.contains(where: ClipVersion(clip).matches) { session.model.queue.enqueue(clip.id) }
                          }
                          Button("删除记录…  ⌫", role: .destructive) { session.beginWork("delete", item: clip) }
                            .disabled(clip.pinned || !session.canOrganize)
                        }.disabled(session.renaming != nil).id(i)
                      }
                    }
                  }
                }.onAppear { reader.scrollTo(session.index) }.onChange(of: session.index) {
                  _, index in reader.scrollTo(index)
                }
              }
            }
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(session.draft == nil)
        if let draft = session.renaming {
          if !draft.error.isEmpty { Text(draft.error).font(.caption).foregroundStyle(.red) }
        } else if session.draft != nil {
          if !session.boardError.isEmpty { Text(session.boardError).font(.caption).foregroundStyle(Color.studioAccent) }
        } else if session.pendingUnpin != nil {
          HStack {
            Text("已超过普通保留期，取消固定将删除这条记录。")
            Button("保留") { session.pendingUnpin = nil }
            Button("取消固定并删除", role: .destructive) { session.confirmUnpin() }
          }
        } else if !session.message.isEmpty || session.canUndoOrganization {
          HStack {
            Text(session.message).font(.caption).lineLimit(1)
            if session.canUndoOrganization { Button("撤销整理") { session.undoOrganization() }.help("⌘Z") }
          }.buttonStyle(.plain)
        }
        HStack(spacing: 8) {
          HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.studioDetail)
            TextField("搜索", text: $session.query).help("支持拼音和来源 · ⌘F 聚焦，再按一次筛选")
              .textFieldStyle(.plain).focused($searching).font(.system(size: 13))
          }.padding(.horizontal, 8).frame(width: compact ? 110 : 176, height: 28)
            .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
            .disabled(session.draft != nil || session.renaming != nil)
          PickerBoards(session: session, compact: compact).disabled(session.renaming != nil)
          if let settings = session.settings {
            Button { session.close(); settings() } label: {
              Image(systemName: "gearshape").frame(width: 24, height: 24)
            }.buttonStyle(.plain).panelHint("打开七巧 ⌘,").accessibilityLabel("打开七巧")
          }
          Button { session.close() } label: {
            Image(systemName: "xmark").frame(width: 24, height: 24)
          }.accessibilityLabel("关闭").buttonStyle(.plain).panelHint("关闭 Esc")
        }.padding(.horizontal, 4)
      }
    }.padding(.horizontal, 12).padding(.vertical, 9)
      .frame(maxWidth: .infinity, maxHeight: .infinity).foregroundStyle(Color(nsColor: .labelColor))
      .menuBarGlass()
      .overlay(alignment: .top) {
        if session.preview == nil && session.work == nil && session.draft == nil && session.batch == nil {
          Capsule().fill(Color.clayCaption.opacity(0.55)).frame(width: 48, height: 3)
            .frame(width: 120, height: 12).contentShape(Rectangle()).panelHint("向上拖动调整历史高度")
            .gesture(DragGesture(minimumDistance: 2).onChanged { _ in session.adjustHeight?() })
        }
      }
      .panelHintLayer()
      .onGeometryChange(for: Bool.self) { $0.size.width < 760 } action: { compact = $0 }
      .disabled(session.destination != nil)
      .allowsHitTesting(session.destination == nil)
      .overlay(alignment: .bottomTrailing) {
        if let destination = session.destination {
          PickerDestinationView(session: session, destination: destination)
            .padding(12)
        }
      }
      .onChange(of: session.destination == nil) { _, closed in searching = closed && session.draft == nil }
      .onAppear { searching = true }
      .onChange(of: session.preview == nil) { _, closed in searching = closed && session.draft == nil }
      .onChange(of: searching) { _, value in session.searchFocus = value }
      .onChange(of: session.searchFocus) { _, value in searching = value }
      .onChange(of: session.work != nil) { _, active in searching = !active }
      .onChange(of: session.batch != nil) { _, active in searching = !active }
      .onChange(of: session.draft?.id) { _, id in searching = id == nil }
      .onChange(of: session.model.note) { _, note in
        if !note.isEmpty { session.message = note }
      }
      .onChange(of: session.model.history.boards) { _, boards in
        if let id = session.filter.boardID, !boards.contains(where: { $0.id == id }) {
          session.scope()
        }
      }
      .task(id: request) { await session.refresh(request) }
  }
}
