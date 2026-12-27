import Foundation

struct ShelfDeck: Sendable {
  struct Page: Identifiable, Sendable {
    let id: UUID
    var name: String
    var pinned: Bool
    var list: Bool?
    var color: Int
    var shelf: Shelf
    // In-memory only. A user edit or pin makes the page permanent, while a
    // session containing only temporary captures should leave no empty archive row.
    var temporaryShots = false

    init(
      id: UUID = UUID(), name: String, pinned: Bool = false, list: Bool? = nil,
      color: Int = 0, shelf: Shelf = Shelf()
    ) {
      self.id = id
      self.name = name
      self.pinned = pinned
      self.list = list
      self.color = color
      self.shelf = shelf
    }
  }

  enum Failure: String, LocalizedError {
    case invalid = "暂存架资料不完整，请重新载入"
    case limit = "最多打开 32 个暂存架，请先关闭一个"
    case name = "请用 1 至 32 个字符，避免换行或过长的组合字符"
    case duplicate = "已有同名暂存架，请换个名称"
    case color = "请选择有效的暂存架颜色"
    case pinned = "请先取消固定再关闭暂存架"
    case unavailable = "暂存架已变化，请重新选择"
    case same = "请选择另一个暂存架"
    case selection = "所选项目已变化，请重新选择"
    case archive = "暂无可重新打开的暂存架"
    case undo = "暂无可撤销的跨架操作"
    var errorDescription: String? { rawValue }
  }

  private struct Transfer: Sendable {
    let from: UUID
    let to: UUID
    var source: Shelf
    var destination: Shelf
    var trashID: UUID?
  }

  static let maxPages = 32
  private(set) var pages: [Page]
  private(set) var selected: UUID
  private var closed: [Page] = []
  private var previous: Transfer?
  private var undoneTrashTransfers = Set<UUID>()
  var fileRevision = UUID()

  init() {
    let page = Page(name: "暂存架")
    pages = [page]
    selected = page.id
  }

  init(pages: [Page], selected: UUID) throws {
    guard pages.count <= Self.maxPages else { throw Failure.limit }
    let ids = Set(pages.map(\.id))
    guard ids.count == pages.count, ids.contains(selected) else { throw Failure.invalid }
    var names = Set<String>()
    self.pages = try pages.map { page in
      var page = page
      page.name = try Self.checked(page.name, color: page.color)
      guard names.insert(page.name.lowercased()).inserted else { throw Failure.duplicate }
      let urls = Set(page.shelf.urls)
      guard urls.allSatisfy(\.isFileURL), urls.count == page.shelf.urls.count,
        page.shelf.missing.isSubset(of: urls),
        page.shelf.accesses.keys.allSatisfy(urls.contains)
      else { throw Failure.invalid }
      return page
    }
    self.selected = selected
  }

  private static func checked(_ name: String, color: Int) throws -> String {
    let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...32).contains(value.count), value.utf8.count <= 256,
      value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    else { throw Failure.name }
    guard (0...5).contains(color) else { throw Failure.color }
    return value
  }

  private static func available(_ base: String, excluding others: [Page], numbered: Bool = false)
    -> String
  {
    let taken = Set(others.map { $0.name.lowercased() })
    var candidate = numbered ? base + " 2" : base
    var n = numbered ? 3 : 2
    while taken.contains(candidate.lowercased()) {
      let suffix = " " + String(n)
      var stem = String(base.prefix(32 - suffix.count))
      while stem.utf8.count + suffix.utf8.count > 256 { stem.removeLast() }
      candidate = (stem.isEmpty ? "暂存架" : stem) + suffix
      n += 1
    }
    return candidate
  }

  private var index: Int { pages.firstIndex { $0.id == selected } ?? 0 }
  var current: Page { pages[index] }
  var shelf: Shelf {
    get { current.shelf }
    set {
      fileRevision = UUID()
      pages[index].shelf = newValue
      previous = nil
    }
  }
  mutating func togglePin(_ id: UUID) {
    guard let i = pages.firstIndex(where: { $0.id == id }) else { return }
    pages[i].pinned.toggle()
  }

  mutating func removeReference(_ url: URL, from origin: UUID, revision: UUID) {
    guard fileRevision == revision, let i = pages.firstIndex(where: { $0.id == origin }),
      pages[i].shelf.urls.contains(url), pages[i].shelf.accesses[url]?.owns(url) != true else { return }
    ShelfRemoval(pages[i].shelf, selection: [url]).apply(to: &pages[i].shelf)
    previous = nil
    fileRevision = UUID()
  }

  // A drag can finish after the user switches pages. Never remove a replacement
  // at the same path, or release the only backing file for a temporary export.
  mutating func finishFileDrag(from origin: UUID, revision: UUID, urls: [URL]) {
    guard fileRevision == revision, let i = pages.firstIndex(where: { $0.id == origin }) else { return }
    let source = pages[i].shelf
    let delivered = Set(urls).intersection(source.urls).subtracting(source.missing).filter {
      source.accesses[$0]?.owns($0) != true
    }
    guard !delivered.isEmpty else { return }
    ShelfRemoval(source, selection: delivered).apply(to: &pages[i].shelf)
    previous = nil
    fileRevision = UUID()
  }

  // Background intake must survive undoing a foreground transfer.
  mutating func appendWatched(_ additions: Shelf, to page: UUID) throws {
    guard let i = pages.firstIndex(where: { $0.id == page }) else { throw Failure.unavailable }
    pages[i].shelf.mergeSession(additions)
    if previous?.from == page { previous?.source.mergeSession(additions) }
    if previous?.to == page { previous?.destination.mergeSession(additions) }
    fileRevision = UUID()
  }

  var canReopen: Bool { !closed.isEmpty && pages.count < Self.maxPages }
  var temporaryShotURLs: Set<URL> {
    var urls = Set<URL>()
    for page in pages + closed {
      for url in page.shelf.urls where page.shelf.accesses[url]?.sealedShot != nil { urls.insert(url) }
    }
    return urls
  }
  var hasTemporaryShots: Bool { !temporaryShotURLs.isEmpty }
  // Menus can outlive the archive. Never capture file scopes or temporary contents there.
  struct ClosedPage: Identifiable, Equatable {
    let id: UUID
    let name: String
    let count: Int
  }
  var recentlyClosed: [ClosedPage] {
    closed.reversed().map { ClosedPage(id: $0.id, name: $0.name, count: $0.shelf.urls.count) }
  }
  var canUndo: Bool { previous != nil }

  mutating func create() throws {
    guard pages.count < Self.maxPages else { throw Failure.limit }
    let page = Page(
      name: Self.available("暂存架", excluding: pages + closed, numbered: !pages.isEmpty))
    pages.append(page)
    selected = page.id
  }

  // A capture session owns its page, never whichever shelf happens to be selected.
  // Commit it without selecting it, or invalidating an unrelated cross-shelf undo.
  mutating func storeShots(_ contents: Shelf, on target: UUID?, replacing old: Shelf) throws -> UUID {
    if let target {
      guard let i = pages.firstIndex(where: { $0.id == target }),
        pages[i].shelf.matchesShots(old) else { throw Failure.unavailable }
      pages[i].shelf = contents
      if previous?.from == target || previous?.to == target { previous = nil }
      fileRevision = UUID()
      return target
    }
    guard pages.count < Self.maxPages else { throw Failure.limit }
    var page = Page(name: Self.available("连续截图", excluding: pages + closed), list: true,
                    color: 2, shelf: contents)
    page.temporaryShots = true
    pages.append(page)
    fileRevision = UUID()
    return page.id
  }

  // Only discard the session's own references. A page may have been reused or
  // closed since the review window was opened. Never discard unrelated files.
  mutating func discardShots(on target: UUID, matching batch: Shelf) {
    func remove(_ page: inout Page) {
      let owned = Set(batch.urls.filter { url in
        batch.accesses[url]?.isPromised == true && page.shelf.accesses[url] === batch.accesses[url]
      })
      page.shelf.urls.removeAll(where: owned.contains)
      page.shelf.missing.subtract(owned)
    }
    if let i = pages.firstIndex(where: { $0.id == target }) {
      remove(&pages[i])
      if pages.count > 1, pages[i].temporaryShots, !pages[i].pinned, pages[i].shelf.urls.isEmpty {
        pages.remove(at: i)
        if selected == target { selected = pages[min(i, pages.count - 1)].id }
      }
    } else if let i = closed.firstIndex(where: { $0.id == target }) {
      remove(&closed[i])
      if closed[i].temporaryShots, closed[i].shelf.urls.isEmpty { closed.remove(at: i) }
    }
    if previous?.from == target || previous?.to == target { previous = nil }
    fileRevision = UUID()
  }

  mutating func select(_ id: UUID) throws {
    guard pages.contains(where: { $0.id == id }) else { throw Failure.unavailable }
    selected = id
  }

  mutating func edit(name: String, pinned: Bool, list: Bool?, color: Int) throws {
    let value = try Self.checked(name, color: color)
    guard
      !pages.contains(where: { $0.id != selected && $0.name.lowercased() == value.lowercased() })
    else { throw Failure.duplicate }
    let i = index
    pages[i].temporaryShots = false
    pages[i].name = value
    pages[i].pinned = pinned
    pages[i].list = list
    pages[i].color = color
  }

  mutating func close() throws {
    guard !current.pinned else { throw Failure.pinned }
    let i = index
    if previous?.from == selected || previous?.to == selected { previous = nil }
    if !current.shelf.urls.isEmpty { fileRevision = UUID() }
    closed.append(pages.remove(at: i))
    if closed.count > 5 { closed.removeFirst() }
    if pages.isEmpty {
      try create()
    } else {
      selected = pages[min(i, pages.count - 1)].id
    }
  }

  mutating func reopen(_ id: UUID? = nil) throws {
    guard pages.count < Self.maxPages else { throw Failure.limit }
    guard let requested = id ?? closed.last?.id else { throw Failure.archive }
    guard let index = closed.lastIndex(where: { $0.id == requested }) else {
      throw Failure.unavailable
    }
    var page = closed.remove(at: index)
    if !page.shelf.urls.isEmpty { fileRevision = UUID() }
    page.name = Self.available(page.name, excluding: pages)
    pages.append(page)
    selected = page.id
  }

  mutating func transfer(_ urls: Set<URL>, to id: UUID, copy: Bool) throws {
    guard id != selected else { throw Failure.same }
    guard let destination = pages.firstIndex(where: { $0.id == id }) else {
      throw Failure.unavailable
    }
    let source = shelf
    let ordered = source.urls.filter(urls.contains)
    guard !urls.isEmpty, Set(ordered) == urls else { throw Failure.selection }

    // No file reads or new scope requests. Keep a working reference when either copy is missing.
    let original = pages[destination].shelf
    var target = original
    var known = Set(target.urls)
    for url in ordered {
      if known.insert(url).inserted {
        target.urls.append(url)
        if source.missing.contains(url) { target.missing.insert(url) }
      }
      let repair = target.missing.contains(url) && !source.missing.contains(url)
      if repair { target.missing.remove(url) }
      if let access = source.accesses[url], repair || target.accesses[url] == nil {
        target.accesses[url] = access
      }
    }
    if copy, target.urls.count == original.urls.count, target.missing == original.missing,
      target.accesses.count == original.accesses.count
    {
      return
    }

    fileRevision = UUID()
    previous = Transfer(from: selected, to: id, source: source, destination: original)
    pages[destination].shelf = target
    if !copy {
      let i = index
      pages[i].shelf.urls.removeAll(where: urls.contains)
      pages[i].shelf.missing.subtract(urls)
    }
  }

  mutating func undo() throws {
    guard let previous,
      let from = pages.firstIndex(where: { $0.id == previous.from }),
      let to = pages.firstIndex(where: { $0.id == previous.to })
    else { throw Failure.undo }
    // Restore only the two shelves, not later selection, metadata or unrelated pages.
    fileRevision = UUID()
    pages[from].shelf = previous.source
    pages[to].shelf = previous.destination
    if let token = previous.trashID { undoneTrashTransfers.insert(token) }
    self.previous = nil
  }
}

extension ShelfDeck {
  // This check runs on the UI thread. The file operation must still validate the
  // actual file and its parent directory before moving anything.
  private static func ordinaryFile(_ url: URL) -> Bool {
    guard url.isFileURL, url.host?.isEmpty != false || url.host == "localhost",
      url.query == nil, url.fragment == nil, !url.hasDirectoryPath,
      !url.path.utf8.contains(0), url.path.hasPrefix("/"), url.path != "/",
      !url.pathComponents.contains("."), !url.pathComponents.contains(".."),
      !ShelfPromiseDirectory.contains(url)
    else { return false }
    // ShelfScratch.isTemporary resolves symlinks. Keep this preliminary test lexical.
    func path(_ value: String) -> String {
      let lower = value.lowercased()
      if lower.hasPrefix("/private/var/") || lower.hasPrefix("/private/tmp/") {
        return String(lower.dropFirst("/private".count))
      }
      return lower
    }
    let scratch = path(FileManager.default.temporaryDirectory.path) + "/qiqiao-shelf-v1"
    let file = path(url.path)
    return file != scratch && !file.hasPrefix(scratch + "/")
  }

  private static func ordinaryAccess(_ access: ShelfAccess?) -> Bool {
    access?.content == nil && access?.isPromised != true
  }

  func canRelocate(_ source: URL, to destination: URL) -> Bool {
    guard Self.ordinaryFile(source), Self.ordinaryFile(destination),
      shelf.urls.contains(source), !shelf.missing.contains(source),
      Self.ordinaryAccess(shelf.accesses[source])
    else { return false }
    return !pages.contains { $0.shelf.urls.contains(destination) }
  }

  // The disk operation has succeeded. The original page may have been switched,
  // closed or transferred in the meantime, so do not repeat the selection check.
  mutating func relocate(_ source: URL, to destination: URL, access: ShelfAccess?) {
    guard source != destination, Self.ordinaryFile(source), Self.ordinaryFile(destination),
      Self.ordinaryAccess(access)
    else { return }
    updateReferences(to: source) { shelf, index in
      guard Self.ordinaryAccess(shelf.accesses[destination]) else { return false }
      // Capture scopes before urls.didSet releases entries that leave the page.
      let retained = access ?? shelf.accesses[destination]
      if let existing = shelf.urls.firstIndex(of: destination) {
        shelf.urls.remove(at: max(index, existing))
        if index < existing { shelf.urls[index] = destination }
      } else {
        shelf.urls[index] = destination
      }
      shelf.missing.remove(source)
      shelf.missing.remove(destination)
      shelf.accesses[destination] = retained
      return true
    }
  }

  mutating func markRelocationUncertain(_ source: URL) {
    guard Self.ordinaryFile(source) else { return }
    updateReferences(to: source) { shelf, _ in
      let released = shelf.accesses.removeValue(forKey: source) != nil
      return shelf.missing.insert(source).inserted || released
    }
  }

  private mutating func updateReferences(
    to source: URL, edit: (inout Shelf, Int) -> Bool
  ) {
    var changed = false
    func update(_ shelf: inout Shelf) {
      guard let index = shelf.urls.firstIndex(of: source),
        Self.ordinaryAccess(shelf.accesses[source])
      else { return }
      if edit(&shelf, index) { changed = true }
    }
    for i in pages.indices { update(&pages[i].shelf) }
    for i in closed.indices { update(&closed[i].shelf) }
    if var transfer = previous {
      update(&transfer.source)
      update(&transfer.destination)
      previous = transfer
    }
    if changed { fileRevision = UUID() }
  }
}

extension ShelfDeck {
  struct TrashPlacement: Sendable {
    let source: URL
    fileprivate struct Position: Sendable {
      let index: Int
      let before: URL?
      let after: URL?
      let missing: Bool
    }
    fileprivate var pages: [UUID: Position] = [:]
    fileprivate var transfer: UUID?
    fileprivate var prior: [UUID: Position] = [:]
    fileprivate var participants: Set<UUID> = []
  }

  // Store only insertion points. Holding a Shelf here would retain unrelated temporary
  // content and restoring it would overwrite edits made while the file was in the Trash.
  mutating func detachTrashed(_ source: URL) -> TrashPlacement {
    var result = TrashPlacement(source: source)
    guard Self.ordinaryFile(source) else { return result }
    func detach(_ shelf: inout Shelf) -> TrashPlacement.Position? {
      guard let i = shelf.urls.firstIndex(of: source), Self.ordinaryAccess(shelf.accesses[source])
      else { return nil }
      let position = TrashPlacement.Position(
        index: i, before: i > 0 ? shelf.urls[i - 1] : nil,
        after: i + 1 < shelf.urls.count ? shelf.urls[i + 1] : nil,
        missing: shelf.missing.remove(source) != nil)
      shelf.urls.remove(at: i)
      return position
    }
    for i in pages.indices {
      let id = pages[i].id
      result.pages[id] = detach(&pages[i].shelf)
    }
    for i in closed.indices {
      let id = closed[i].id
      result.pages[id] = detach(&closed[i].shelf)
    }
    if var snapshot = previous {
      result.prior[snapshot.from] = detach(&snapshot.source)
      result.prior[snapshot.to] = detach(&snapshot.destination)
      if !result.prior.isEmpty || result.pages[snapshot.from] != nil
        || result.pages[snapshot.to] != nil
      {
        if snapshot.trashID == nil { snapshot.trashID = UUID() }
        result.transfer = snapshot.trashID
        result.participants = [snapshot.from, snapshot.to]
        previous = snapshot
      }
    }
    if !result.pages.isEmpty || !result.prior.isEmpty { fileRevision = UUID() }
    return result
  }

  mutating func restoreTrashed(_ placement: TrashPlacement, access: ShelfAccess?) -> Bool {
    let source = placement.source
    guard Self.ordinaryAccess(access), !placement.pages.isEmpty || !placement.prior.isEmpty
    else { return false }
    var positions = placement.pages
    // A cross-shelf undo may already have made its saved shelves the live ones.
    if let token = placement.transfer, undoneTrashTransfers.contains(token) {
      for id in placement.participants { positions[id] = placement.prior[id] }
    }
    var changed = false
    var complete = true
    func insert(_ point: TrashPlacement.Position?, into shelf: inout Shelf) {
      guard let point else { return }
      guard !shelf.urls.contains(source) else {
        complete = false
        return
      }
      let next = point.after.flatMap { shelf.urls.firstIndex(of: $0) }
      let prior = point.before.flatMap { shelf.urls.firstIndex(of: $0) }
      let index = next ?? prior.map { $0 + 1 } ?? min(point.index, shelf.urls.count)
      shelf.urls.insert(source, at: index)
      if point.missing {
        shelf.missing.insert(source)
      } else {
        shelf.accesses[source] = access
      }
      changed = true
    }
    if var snapshot = previous {
      // A newer transfer captured the post-trash state, so patch its pre-transfer
      // positions too. Its undo must not silently discard a later file restoration.
      let prior =
        placement.transfer != nil && snapshot.trashID == placement.transfer
        ? placement.prior : positions
      insert(prior[snapshot.from], into: &snapshot.source)
      insert(prior[snapshot.to], into: &snapshot.destination)
      previous = snapshot
    }
    for i in pages.indices {
      let point = positions.removeValue(forKey: pages[i].id)
      insert(point, into: &pages[i].shelf)
    }
    for i in closed.indices {
      let point = positions.removeValue(forKey: closed[i].id)
      insert(point, into: &closed[i].shelf)
    }
    if changed { fileRevision = UUID() }
    return changed && complete && positions.isEmpty
  }
}
