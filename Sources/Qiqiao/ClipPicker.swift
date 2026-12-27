import SwiftUI

// A shortcut can be used while the workspace has a draft, a filter or another module open.
@MainActor final class ClipPicker: NSObject, NSWindowDelegate {
  var makeProgress: () -> QueueProgress = { QueueProgress() }
  private var panel: PickerPanel?
  private var reader: NSPanel?

  static func previewFrame(_ item: Clip, above base: CGRect, in screen: CGRect, below: Bool = false) -> CGRect {
    let size = readingSize(item, in: screen.size)
    if below {
      let height = max(0, min(size.height, base.minY - screen.minY - 16))
      return CGRect(x: screen.midX - size.width / 2, y: base.minY - height - 8,
        width: size.width, height: height)
    }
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

  private var escapeMonitor: Any?
  var visible: Bool { panel?.isVisible == true && panel?.isOnActiveSpace == true }

  func toggleOff(queue: Bool) -> Bool {
    guard visible, let panel, let session = panel.session, session.canSearch,
      session.queueMode == queue, queue || (panel.isKeyWindow && panel.occlusionState.contains(.visible))
    else { return false }
    if session.executing { session.editQueue(); return true }
    dismiss()
    return true
  }

  func switchMode(queue: Bool, target: PasteTarget?, focus: Bool) -> Bool {
    guard let panel, let session = panel.session else { return false }
    guard session.canSearch else {
      panel.makeKeyAndOrderFront(nil)
      return true
    }
    session.target = target
    if focus && session.executing { session.editQueue() }
    session.setQueueMode(queue)
    if focus { panel.makeKeyAndOrderFront(nil) }
    else { panel.orderFrontRegardless() }
    return true
  }

  func advance() {
    guard let session = panel?.session, session.canSearch, session.queueMode else { return }
    if session.executing { session.advanceQueue() } else { session.startQueue() }
  }

  private func observeEscape(_ enabled: Bool) {
    if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor); self.escapeMonitor = nil }
    guard enabled, AXIsProcessTrusted() else { return }
    escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard event.keyCode == 53, !event.isARepeat,
        event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
        let self, self.visible, self.panel?.session?.canSearch == true else { return }
      self.dismiss()
    }
  }

  static func placement(in frame: CGRect, size: CGSize, top: Bool, queueCount: Int? = nil) -> CGRect {
    if let queueCount {
      let width = min(336, frame.width - 16)
      let height = min(frame.height - 16, 98 + CGFloat(min(5, max(1, queueCount))) * 38)
      return CGRect(x: frame.maxX - width - 12, y: frame.maxY - height - 12,
        width: width, height: height)
    }
    return CGRect(x: frame.midX - size.width / 2, y: top ? frame.maxY - size.height - 8 : frame.minY + 8,
      width: size.width, height: size.height)
  }

  static func panelSize(_ entries: some Collection<Clip>, in screen: CGSize) -> CGSize {
    let count = min(7, max(3, entries.count))
    let width = min(screen.width - 16, CGFloat(count * 210 + 22))
    let rich = entries.prefix(count).contains {
      $0.title.count > 36 || $0.title.prefix(40).contains("\n")
        || ClipKind.image.includes($0)
    }
    let height: CGFloat = rich ? 214 : 178
    return CGSize(width: width, height: min(screen.height - 16, height))
  }

  static func readingSize(_ item: Clip, in screen: CGSize) -> CGSize {
    let image = ClipImage.supports(item)
    let width = min(screen.width - 16, image ? 920 : 700)
    let height: CGFloat
    if image || item.partCount > 1 || item.sheetBlocks != nil {
      height = 640
    } else if let bytes = item.compactText?.block(0) ?? item.parts.first?[NSPasteboard.PasteboardType.string.rawValue] {
      let sample = String(decoding: bytes.prefix(4096), as: UTF8.self)
      let bounds = (sample as NSString).boundingRect(
        with: CGSize(width: max(1, width - 80), height: 620), options: [.usesLineFragmentOrigin, .usesFontLeading],
        attributes: [.font: NSFont.systemFont(ofSize: 16)], context: nil)
      height = min(680, max(164, ceil(bounds.height * 1.25) + 104))
    } else { height = 220 }
    return CGSize(width: width, height: min(screen.height - 16, height))
  }

  func present(_ model: Model, target: PasteTarget?, queue: Bool = false, settings: (() -> Void)? = nil) {
    dismiss()
    let screen =
      NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    guard let frame = screen?.visibleFrame else { return }
    let size = Self.panelSize(model.history.entries, in: frame.size)
    let window = PickerPanel(
      contentRect: CGRect(origin: .zero, size: size),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let session = PickerSession(model: model, target: target, progress: makeProgress()) { [weak self, weak window] in
      if let self, self.panel === window { self.dismiss() }
    }
    session.hideForTransition = { [weak window] in
      window?.makeFirstResponder(nil)
      window?.orderOut(nil)
    }
    session.presentQueue = { [weak window] running in
      guard let window else { return }
      window.becomesKeyOnlyIfNeeded = running
      window.contentView?.layoutSubtreeIfNeeded()
      if running {
        window.orderFrontRegardless()
      } else {
        window.makeKeyAndOrderFront(nil)
      }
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
      let base = size.height + ((window as? PickerPanel)?.session?.queueMode == true ? PickerQueue.extraHeight : 0)
      let width = expanded ? min(frame.width - 16, max(size.width, 980)) : size.width
      let height = expanded ? min(frame.height - 16, 780) : min(frame.height - 16, max(base, manualHeight ?? 0))
      let state = (window as? PickerPanel)?.session
      let rect = Self.placement(in: frame, size: CGSize(width: width, height: height),
        top: state?.atTop == true, queueCount: state?.executing == true ? state?.executionCount : nil)
      if window.frame != rect { window.setFrame(rect, display: true) }
    }
    session.adjustHeight = { [weak window] in
      guard let window else { return }
      let mouseY = NSEvent.mouseLocation.y
      let distance = window.session?.atTop == true ? frame.maxY - mouseY : mouseY - frame.minY
      manualHeight = min(frame.height - 16, distance - 8)
      place(window, expanded: false)
    }
    session.resizePreview = { [weak self, weak window, weak session] expanded in
      guard let self, let window, let session, self.panel === window else { return }
      if let item = session.readingItem {
        // Temporarily make room only if the user stretched history almost to the top.
        let limit = max(size.height + (session.queueMode ? PickerQueue.extraHeight : 0), frame.height - 24 - 164)
        if window.frame.height > limit {
          window.setFrame(Self.placement(in: frame, size: CGSize(width: size.width, height: limit), top: session.atTop), display: true)
        }
        self.showReader(session, above: window, frame: Self.previewFrame(item, above: window.frame, in: frame, below: session.atTop))
      } else {
        self.hideReader()
        place(window, expanded: expanded)
      }
    }
    window.setFrameOrigin(CGPoint(x: frame.midX - size.width / 2, y: frame.minY + 8))
    window.delegate = self
    window.session = session
    panel = window
    session.modeChanged = { [weak self] enabled in self?.observeEscape(enabled) }
    session.setQueueMode(queue)
    if queue { window.makeKeyAndOrderFront(nil) }
    else {
      window.makeKeyAndOrderFront(nil)
      DispatchQueue.main.async { [weak window] in
        if window?.session?.queueMode == false { window?.focusSearch() }
      }
    }
  }

  func windowDidResignKey(_ notification: Notification) {
    guard let window = notification.object as? PickerPanel, window === panel else { return }
    // Field editor / input method transitions may reclaim key status during this event.
    DispatchQueue.main.async { [weak self, weak window] in
      guard let self, let window, self.panel === window, !window.isKeyWindow,
        window.session?.queueMode == false, window.session?.work == nil else { return }
      self.dismiss()
    }
  }

  func dismiss() {
    guard let window = panel else { return }
    hideReader()
    panel = nil
    window.session?.setQueueMode(false)
    window.session?.active = false
    window.session = nil
    window.delegate = nil
    window.orderOut(nil)
    window.contentView = nil
  }
}

final class PickerPanel: NSPanel {
  override var canBecomeKey: Bool { session?.executing != true }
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
    if event.type == .keyDown, session?.executing == true {
      if event.keyCode == 53 { session?.close() }
      else if event.keyCode == 9, event.modifierFlags.intersection([.control, .option, .shift, .command]) == .command {
        // A local paste never reached the destination. Keep this item and never replay the key.
        session?.progress.pause("已暂停，请点回输入框")
        session?.yieldQueueFocus()
      } else { super.sendEvent(event) }
      return
    }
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
    guard session?.executing != true else { return false }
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
  var target: PasteTarget?
  private(set) var queueMode = false
  var atTop = false { didSet { if oldValue != atTop { resizeForContent() } } }
  private(set) var executing = false
  var executionCount: Int { model.queue.completed.count + model.queue.ids.count }
  @ObservationIgnored var hideForTransition: (() -> Void)?
  @ObservationIgnored var presentQueue: ((Bool) -> Void)?

  func startQueue(format: PasteFormat = .automatic) {
    guard queueMode, canSearch, !executing, !model.queue.ids.isEmpty, PasteTarget.sessionActive,
      !model.historyStorage.restoring, !model.clipMigration.busy else { return }
    preview = nil
    progress.start(model, format: format)
    guard model.queue.prepared != nil else { return }
    hideForTransition?()
    executing = true
    resizeForContent()
    presentQueue?(true)
  }

  func yieldQueueFocus() {
    guard active, executing else { return }
    // Drop any keyboard focus held by the nonactivating panel without moving it
    // or activating a previously used application.
    hideForTransition?()
    presentQueue?(true)
  }

  func resumeQueue(previous: Bool = false) {
    guard active, executing, canSearch, PasteTarget.sessionActive else { return }
    if previous {
      guard !model.queue.completed.isEmpty else { return }
      progress.stop()
      model.queue.undo()
    }
    yieldQueueFocus()
    progress.resume(model)
  }

  func editQueue() {
    guard executing else { return }
    progress.stop()
    model.queue.invalidate()
    message = ""
    hideForTransition?()
    executing = false
    resizeForContent()
    presentQueue?(false)
  }
  let progress: QueueProgress
  @ObservationIgnored var modeChanged: ((Bool) -> Void)?

  func setQueueMode(_ enabled: Bool) {
    guard enabled != queueMode else { return }
    progress.stop()
    preview = nil
    queueMode = enabled
    if executing {
      model.queue.invalidate()
      if model.queue.ids.isEmpty { model.queue = PasteQueue() }
      executing = false
    }
    atTop = false
    model.collectingCopies = false
    message = ""
    modeChanged?(enabled)
    resizeForContent()
  }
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
    else { message = "记录或收藏板已变化，请重新选择"; return }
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
    if !queueMode, !flags.isEmpty, canOrganize, current.indices.contains(index) {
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
    } else if queueMode {
      if let event = NSApp.currentEvent, event.type == .leftMouseUp && event.clickCount > 1 { return }
      if let position = model.queue.ids.firstIndex(of: item.id) {
        model.queue.remove(at: position)
      } else { use(i, expected: ClipVersion(item)) }
    } else if useImmediately { use(i, expected: ClipVersion(item)) }
    else { select(item, previewing: preview != nil) }
  }

  func pasteBatch(_ item: Clip) {
    guard !queueMode, canOrganize, batch != nil, let target, let version = copy(item, .original) else { return }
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
      && !model.clipMigration.busy && !showingFirstMatches
  }
  var showingFirstMatches: Bool { page?.complete == false && page?.request == request }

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
          message = name.map { "已移入「" + $0 + "」" } ?? "已移出收藏板并加星标"
        } else if case .star(let value) = action {
          message = value ? "已加星标" : "已取消星标"
        } else {
          message = item.pinned ? "已取消固定" : "已固定"
        }
      }
      return true
    } catch ClipBatch.Failure.expiredFavorite {
      pendingUnpin = ClipVersion(item)
    } catch { message = "记录或收藏板已变化，请重新选择" }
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

  // A local rename changes no history offsets. For a text search, keep only
  // the layout while the index refilters. Keyboard and pointer actions must
  // still use the authoritative page, never a potentially stale name match.
  private var renameLayout: ClipPage?
  func displayPage(for key: ClipRequest) -> ClipPage? {
    if page?.request == key { return page }
    return renameLayout?.request == key ? renameLayout : nil
  }

  func keepPageAfterRename(_ previous: ClipRequest) {
    guard let source = displayPage(for: previous), source.complete,
      previous.generation &+ 1 == model.historyGeneration else { return }
    let next = request
    guard previous.day == next.day, previous.calendar == next.calendar, previous.clockRevision == next.clockRevision,
      previous.criteria == next.criteria, previous.text == next.text else { return }
    let layout = ClipPage(request: next, offsets: source.offsets,
                          removable: source.removable, sources: source.sources)
    if next.text.isEmpty { page = layout } else { renameLayout = layout }
  }

  func undoOrganization() {
    guard canOrganize, let (generation, changes) = undoMark,
      generation == model.historyGeneration, !changes.isEmpty
    else { message = "没有可撤销的整理操作"; return }
    let previous = request
    var next = model.history
    var renamed = false
    let positions = Dictionary(uniqueKeysWithValues: next.entries.enumerated().map { ($1.id, $0) })
    for change in changes {
      guard let i = positions[change.stamp.id], change.stamp.matches(next.entries[i]),
        change.pinned || next.entries[i].ordinaryDeadline > Date()
      else { message = "记录已过期，无法撤销"; return }
      renamed = changes.count == 1 && next.entries[i].nickname != change.name
        && next.entries[i].pinned == change.pinned && next.entries[i].boardID == change.board
        && next.entries[i].explicitStar == change.explicitStar
      next.entries[i].pinned = change.pinned
      next.entries[i].boardID = change.board
      next.entries[i].explicitStar = change.explicitStar
      next.entries[i].nickname = change.name
    }
    undoMark = nil
    model.history = next
    feedbackGeneration = model.historyGeneration
    if renamed { keepPageAfterRename(previous) }
    message = renamed && displayPage(for: request) != nil ? "" : "已撤销整理"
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
    progress: QueueProgress = QueueProgress(), close: @escaping () -> Void
  ) {
    self.progress = progress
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
    let recent = !key.criteria.pinned && !key.criteria.starred && key.criteria.boardID == nil
    let result = await model.historyPage(key, newestFirst: recent) { [weak self] first in
      guard let self, self.canSearch, self.preview == nil, key == self.request,
        self.page?.request.text != key.text else { return }
      self.apply(first, for: key)
    }
    guard active, !Task.isCancelled, key == request else { return }
    apply(result, for: key)
  }

  private func apply(_ result: ClipPage?, for key: ClipRequest) {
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
    renameLayout = nil
    page = result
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
        if event.keyCode == 125 && showingFirstMatches { return true }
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
      if queueMode && flags.isEmpty && preview == nil {
        if !event.isARepeat { startQueue() }
        return true
      }
      if flags == .command {
        guard !event.isARepeat, !model.historyStorage.restoring, rows.indices.contains(index),
          !rows[index].expired(at: Date())
        else { return true }
        enqueue(rows[index])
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
      case .quick(let n, let plain):
        if queueMode, rows.indices.contains(n - 1) { click(rows[n - 1]) }
        else { use(n - 1, plain: plain) }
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
    if queueMode && !copyOnly {
      index = position
      enqueue(current[position])
      return
    }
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
        paste: session.queueMode || session.target == nil ? nil : { session.use(session.index, expected: preview, plain: $0 == .plain) })
        .padding(10).menuBarGlass()
    }
  }
}

struct PickerList: View {
  @Bindable var session: PickerSession
  @FocusState private var searching: Bool
  @State private var compact = false

  @ViewBuilder private func recordMenu(_ item: Clip, at i: Int) -> some View {
    if session.renaming == nil {
      Button("仅复制") { session.copyItem(item) }
      if session.target != nil && !session.queueMode {
        ClipPasteActions(item: item) {
          session.use(i, expected: ClipVersion(item), plain: $0 == .plain)
        }
      }
      Divider()
      Button(item.starred ? "取消星标" : "加星标") {
        session.organize(item, .star(!item.starred))
      }
      Menu("移到收藏板") { PickerDestinations(session: session, item: item) }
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
      Button("加入连续粘贴") { session.enqueue(item) }
    }
  }

  private func clearSearch() {
    session.query = ""
    searching = true
  }

  @ViewBuilder private var emptyResults: some View {
    if session.model.historyStorage.locked {
      VStack(spacing: 6) {
        Text("剪贴板存档暂不可用").font(.headline)
        Text("请先在七巧设置中检查存档。").foregroundStyle(Color.clayCaption)
      }
    } else if !session.query.isEmpty {
      VStack(spacing: 10) {
        Text(session.filter.emptyTitle(in: session.model.history.boards)).font(.headline)
          .lineLimit(1).truncationMode(.middle)
        HStack {
          if session.filter != ClipFilter() {
            Button("在全部历史中搜索") { session.filter = ClipFilter(); searching = true }
              .buttonStyle(PanelAction(primary: !session.queueMode))
          }
          Button("清除搜索", action: clearSearch).buttonStyle(PanelAction())
        }
      }
    } else if let id = session.filter.boardID, !session.model.history.entries.contains(where: { $0.boardID == id }) {
      Text("可从历史拖入卡片").foregroundStyle(Color.clayCaption)
    } else if session.filter.starred, !session.model.history.entries.contains(where: { $0.starred }) {
      Text("点卡片上的星星即可加星标").foregroundStyle(Color.clayCaption)
    } else if session.model.history.entries.isEmpty {
      HStack(spacing: 16) {
        VStack(alignment: .leading, spacing: 5) {
          Text(session.model.recording ? "等待下一次复制" : "记录已暂停").font(.headline)
          if !session.model.recording, let until = session.model.resumeTime {
            Text("将在 " + until.formatted(date: .omitted, time: .shortened) + " 自动恢复")
              .foregroundStyle(Color.clayCaption)
          }
        }
        if !session.model.recording {
          Button("恢复记录") { session.model.setRecording(true) }.buttonStyle(PanelAction(primary: !session.queueMode))
        }
      }
    } else {
      VStack(spacing: 10) {
        Text("没有匹配的记录")
        if session.filter != ClipFilter() { Button("清除筛选") { session.filter = ClipFilter() } }
      }
    }
  }

  var body: some View {
    let request = session.request
    let displayed = session.displayPage(for: request)
    let rows = displayed?.rows(for: request, entries: session.model.history.entries) ?? ClipRows()
    VStack(spacing: 8) {
      if session.executing {
        RunningQueue(session: session)
      } else if let work = session.work, session.renaming == nil {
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
        let applyBatch: ((Clip) -> Void)? = session.queueMode || session.target == nil ? nil : { clip in session.pasteBatch(clip) }
        ClipBatchView(
          model: session.model, rows: rows, request: request,
          ready: session.canOrganize && session.page?.request == request, initialSelection: batch, anchor: session.rangeAnchor, end: session.rangeEnd,
          organized: session.rememberOrganization, paste: applyBatch, queued: session.didEnqueue
        ) {
          session.batch = nil
        }.frame(maxWidth: 960)
        Text(session.model.note).font(.caption).lineLimit(1)
      } else {
        if session.queueMode {
          PickerQueue(session: session).disabled(!session.canSearch)
        }
        VStack(spacing: 0) {
          if session.model.historyStorage.restoring || displayed == nil {
            Spacer()
            ProgressView().controlSize(.small)
              .accessibilityLabel(session.model.historyStorage.restoring ? "正在载入剪贴板历史" : "正在搜索记录")
            Spacer()
          } else if rows.isEmpty {
            Spacer()
            emptyResults
            Spacer()
          } else {
            ScrollViewReader { reader in
              if session.cards {
                ClayScroll(.horizontal, mapsVerticalWheel: true) {
                  LazyHStack(spacing: 12) {
                    ForEach(rows.indices, id: \.self) { i in
                      let item = rows[i]
                      ClipCard(
                        model: session.model, item: item, active: session.queueMode ? session.model.queue.ids.contains(item.id) : i == session.index,
                        select: { session.click(item) },
                        use: { session.use(i, expected: ClipVersion(item)) },
                        preview: { session.select(item, previewing: true) },
                        pin: { session.organize(item, .star(!item.starred)) },
                        shortcutNumber: i < 9 ? i + 1 : nil, picker: session
                      )
                      .contextMenu {
                        recordMenu(item, at: i)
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
                            .accessibilityLabel("按原格式拖出").panelHint("拖到收藏板或其他应用")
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
                              }.help(clip.nickname.map { $0 + "\n" + clip.source } ?? clip.source)
                              Spacer()
                              if session.queueMode, let position = session.model.queue.ids.firstIndex(of: clip.id) {
                                QueueNumber(position: position)
                              } else {
                                Text(i < 9 ? "⌘\(i + 1)" : "").monospacedDigit().frame(width: QueueNumber.columnWidth)
                              }
                            }.padding(.horizontal, 10).frame(height: 36)
                              .foregroundStyle(Color.ink)
                              .background(
                                i == session.index ? Color.studioAccent.opacity(0.14) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 9)
                              )
                              .contentShape(Rectangle())
                          }.buttonStyle(.plain).accessibilityAddTraits(
                            i == session.index ? .isSelected : [])
                        }.contextMenu {
                          recordMenu(clip, at: i)
                        }.id(i)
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
        .allowsHitTesting(session.draft == nil && session.page?.request == request)
        if session.draft != nil {
          if !session.boardError.isEmpty { Text(session.boardError).font(.caption).foregroundStyle(Color.studioAccent) }
        } else if session.pendingUnpin != nil {
          HStack {
            Text("已超过普通保留期，取消固定将删除这条记录。")
            Button("保留") { session.pendingUnpin = nil }
            Button("取消固定并删除", role: .destructive) { session.confirmUnpin() }
          }
        } else if !session.message.isEmpty {
          Text(session.message).font(.caption).lineLimit(1)
        }
        HStack(spacing: 8) {
          if let draft = session.renaming, !draft.error.isEmpty {
            Label(draft.error, systemImage: "exclamationmark.circle")
              .font(.callout).foregroundStyle(.red).lineLimit(1)
              .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
          } else {
            HStack(spacing: 5) {
              if session.showingFirstMatches {
                ProgressView().controlSize(.mini).accessibilityLabel("正在搜索全部记录")
              } else {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.studioDetail)
              }
              TextField("搜索", text: $session.query).help("可按拼音或来源搜索。按 ⌘F 聚焦，再按一次筛选")
                .textFieldStyle(.plain).focused($searching).font(.system(size: 13))
              if !session.query.isEmpty {
                Button(action: clearSearch) {
                  Image(systemName: "xmark.circle.fill").foregroundStyle(Color.studioDetail)
                    .frame(width: 18, height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("清除搜索").panelHint("清除搜索")
              }
            }.padding(.horizontal, 8).frame(width: compact ? 110 : 176, height: 28)
              .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
              .disabled(session.draft != nil || session.renaming != nil)
            PickerBoards(session: session, compact: compact).disabled(session.renaming != nil)
          }
          if session.canUndoOrganization && session.canSearch {
            Button { session.undoOrganization() } label: {
              Image(systemName: "arrow.uturn.backward").frame(width: 24, height: 24)
            }.buttonStyle(.plain).accessibilityLabel("撤销整理").panelHint("撤销整理 ⌘Z")
          }
          if !session.queueMode {
            Button { session.setQueueMode(true) } label: {
              let count = session.model.queue.ids.count
              Label(count == 0 ? "连续粘贴" : "连续粘贴 \(count)", systemImage: "list.number")
                .labelStyle(.titleAndIcon).font(.callout).fixedSize()
            }.buttonStyle(PanelAction()).disabled(!session.canSearch)
              .panelHint("按顺序选取多条记录，连续粘贴")
          }
          if let settings = session.settings {
            Button { session.close(); settings() } label: {
              Image(systemName: "gearshape").frame(width: 24, height: 24)
            }.buttonStyle(.plain).panelHint("打开七巧 ⌘,").accessibilityLabel("打开七巧")
          }
          Button { session.atTop.toggle() } label: {
            Image(systemName: session.atTop ? "arrow.down.to.line" : "arrow.up.to.line")
          }.buttonStyle(.plain).accessibilityLabel(session.atTop ? "移到底部" : "移到顶部")
            .panelHint(session.atTop ? "移到底部" : "移到顶部")
          Button { session.close() } label: {
            Image(systemName: "xmark").frame(width: 24, height: 24)
          }.accessibilityLabel("关闭").buttonStyle(.plain).panelHint("关闭 Esc")
        }.padding(.horizontal, 4)
      }
    }.padding(.horizontal, 12).padding(.vertical, 9)
      .frame(maxWidth: .infinity, maxHeight: .infinity).foregroundStyle(Color(nsColor: .labelColor))
      .menuBarGlass()
      .overlay(alignment: session.atTop ? .bottom : .top) {
        if !session.executing && session.preview == nil && session.work == nil && session.draft == nil && session.batch == nil {
          Capsule().fill(Color.clayCaption.opacity(0.55)).frame(width: 48, height: 3)
            .frame(width: 120, height: 12).contentShape(Rectangle()).panelHint("拖动调整历史高度")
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
      .onChange(of: session.model.queue.revision) { if session.executing { session.progress.reconcile(session.model) } }
      .onChange(of: session.model.queue.prepared) { if session.executing { session.progress.reconcile(session.model) } }
      .onChange(of: session.model.collectingCopies) { if session.executing { session.progress.reconcile(session.model) } }
      .onChange(of: session.model.note) { _, note in
        if !session.executing && !note.isEmpty { session.message = note }
      }
      .onChange(of: session.model.history.boards) { _, boards in
        if let id = session.filter.boardID, !boards.contains(where: { $0.id == id }) {
          session.scope()
        }
      }
      .task(id: request) { await session.refresh(request) }
  }
}
