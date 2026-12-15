import Foundation

/// A prepared batch owns only the individual file grants. The watcher can
/// release its directory grant as soon as preparation completes.
struct WatchDelivery: Sendable {
  private struct Entry: Sendable {
    let url: URL
    let stamp: WatchStamp
    let access: ShelfAccess?
  }
  private let entries: [Entry]

  @concurrent static func prepare(_ items: [WatchItem]) async throws -> WatchDelivery {
    try Task.checkCancellation()
    var entries = [Entry]()
    var seen = Set<String>()
    for item in items {
      try Task.checkCancellation()
      guard ShelfIntake.local(item.url), item.stamp.matches(item.url) else {
        throw ShelfIntakeError.changed
      }
      // Never reuse a child URL derived from the scoped folder. Construct and
      // resolve a fresh read-only file bookmark while the folder is available.
      let key = URL(fileURLWithPath: item.url.path, isDirectory: false).standardizedFileURL
      guard seen.insert(item.stamp.identity).inserted else { continue }
      let link = try ShelfLink.make(key)
      // A refresh can also mean an equivalent spelling (/private/var vs /var).
      guard let resolved = link.resolve(),
        resolved.url.standardizedFileURL.path == key.path, item.stamp.matches(resolved.url)
      else { throw ShelfIntakeError.changed }
      // Readability alone can be temporary while the directory scope is live.
      guard !AppEnvironment.sandboxed || resolved.access != nil || ShelfAccess.insideContainer(key) else {
        throw ShelfIntakeError.unavailable
      }
      entries.append(Entry(url: key, stamp: item.stamp, access: resolved.access))
    }
    try Task.checkCancellation()
    return WatchDelivery(entries: entries)
  }

  @MainActor func apply(to model: Model, page: UUID) throws -> Int {
    try Task.checkCancellation()
    guard model.acceptsShelfFiles, !model.shelfStorage.locked,
      !model.shelfStorage.enabled || model.shelfStorage.error.isEmpty
    else { throw ShelfIntakeError.busy }
    var next = model.deck
    guard let target = next.pages.first(where: { $0.id == page }) else {
      throw ShelfDeck.Failure.unavailable
    }
    let existing = Set(target.shelf.urls)
    var additions = Shelf()
    for entry in entries where !existing.contains(entry.url) {
      // The target or the on-disk file may have changed during the actor hop.
      guard entry.stamp.matches(entry.url), FileManager.default.isReadableFile(atPath: entry.url.path)
      else { throw ShelfIntakeError.changed }
      additions.urls.append(entry.url)
      additions.accesses[entry.url] = entry.access
    }
    guard !additions.urls.isEmpty else { return 0 }
    try next.appendWatched(additions, to: page)
    try Task.checkCancellation()
    model.deck = next
    return additions.urls.count
  }
}
