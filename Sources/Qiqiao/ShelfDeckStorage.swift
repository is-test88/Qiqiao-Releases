import Foundation

extension ShelfDeck {
  var isDefaultPage: Bool {
    pages.count == 1 && current.name == "暂存架" && !current.pinned
      && current.list == nil && current.color == 0
  }

  func snapshotForStorage(includingContent: Bool) -> LibrarySnapshot {
    var saved = snapshot
    // A received file is session-only even when the user saves text and images.
    // Also discard stale paths whose access has already been released.
    let temporary = Set(saved.files.filter { url in
      let access = saved.accesses[url]
      return access?.isPromised == true || (!includingContent && access?.content != nil)
        || ShelfPromiseDirectory.contains(url)
    })
    let batchPages = Set(pages.filter { $0.temporaryShots && !$0.pinned }.map(\.id))
    guard !temporary.isEmpty || !batchPages.isEmpty else { return saved }
    saved.files.removeAll(where: temporary.contains)
    saved.accesses = saved.accesses.filter { !temporary.contains($0.key) }
    saved.missing.subtract(temporary)
    if var layout = saved.layout {
      for i in layout.items.indices {
        layout.items[i].urls.removeAll(where: temporary.contains)
      }
      let kept = layout.items.filter { !batchPages.contains($0.id) || !$0.urls.isEmpty }
      if let first = kept.first {
        layout.items = kept
        if !kept.contains(where: { $0.id == layout.selected }) { layout.selected = first.id }
      } else {
        saved.layout = nil
        return saved
      }
      saved.layout = layout
    }
    return saved
  }

  var snapshot: LibrarySnapshot {
    if isDefaultPage {
      return LibrarySnapshot(
        files: shelf.urls, missing: shelf.missing, accesses: shelf.accesses,
        fileRevision: fileRevision)
    }
    var unavailable = Set<URL>()
    var available = Set<URL>()
    var scopes = [URL: ShelfAccess]()
    let items = pages.map { page in
      let shelf = page.shelf
      unavailable.formUnion(shelf.missing)
      available.formUnion(shelf.urls.lazy.filter { !shelf.missing.contains($0) })
      scopes.merge(shelf.accesses, uniquingKeysWith: { first, _ in first })
      return ShelfLayout.Item(
        id: page.id, name: page.name, pinned: page.pinned,
        list: page.list, color: page.color, urls: shelf.urls)
    }
    let layout = ShelfLayout(items: items, selected: selected)
    return LibrarySnapshot(
      files: layout.files, missing: unavailable.subtracting(available),
      accesses: scopes, layout: layout, fileRevision: fileRevision)
  }

  init(restoring snapshot: LibrarySnapshot) throws {
    guard let layout = snapshot.layout else {
      self.init()
      shelf = Shelf(urls: snapshot.files, missing: snapshot.missing, accesses: snapshot.accesses)
      fileRevision = snapshot.fileRevision ?? UUID()
      return
    }
    guard ShelfLayout.valid(layout, files: snapshot.files) else { throw StoreError.damaged }
    let pages = layout.items.map { item in
      var accesses = [URL: ShelfAccess]()
      for url in item.urls { accesses[url] = snapshot.accesses[url] }
      return Page(
        id: item.id, name: item.name, pinned: item.pinned, list: item.list,
        color: item.color,
        shelf: Shelf(
          urls: item.urls,
          missing: snapshot.missing.intersection(item.urls), accesses: accesses))
    }
    try self.init(pages: pages, selected: layout.selected)
    fileRevision = snapshot.fileRevision ?? UUID()
  }
}

extension Model {
  func closeShelf(_ origin: UUID) {
    let receiving = contentPage == origin && contentTask != nil
    guard changeShelf(origin, { try $0.close() }) else { return }
    say(receiving ? "已关闭，正在接收的内容未加入" : "已关闭，可从暂存架菜单重新打开")
  }

  // Bind actions from open menus and dialogs to their original page.
  @discardableResult
  func changeShelf(_ origin: UUID, _ edit: (inout ShelfDeck) throws -> Void) -> Bool {
    guard !shelfStorage.restoring, deck.selected == origin, !busy,
      !imageJob.active, !reading.active
    else {
      say("暂存架已变化或正在处理，请稍后重试")
      return false
    }
    do {
      var next = deck
      try edit(&next)
      deck = next
      return true
    } catch {
      say(error.localizedDescription)
      return false
    }
  }
}
