import Foundation

/// Looking at another image must not change which screenshots will be delivered.
/// Membership is by file identity, output order always comes from the batch.
struct ShotBatchPanelSelection {
  private(set) var preview: URL?
  // An untouched batch includes new captures. After a deliberate choice,
  // even Select All applies only to the pictures the user has seen.
  private var included: Set<URL>?

  func contains(_ url: URL) -> Bool { included?.contains(url) ?? true }

  func targets(_ files: [ShelfImageInput]) -> [ShelfImageInput] {
    files.filter { contains($0.url) }
  }

  mutating func show(_ url: URL) { preview = url }

  mutating func selectAll(_ all: Bool, in order: [URL]) {
    included = all ? Set(order) : []
  }

  mutating func toggle(_ url: URL, in order: [URL]) {
    guard order.contains(url) else { return }
    var selection = included ?? Set(order)
    if selection.remove(url) == nil { selection.insert(url) }
    included = selection
    preview = url
  }

  mutating func reconcile(from old: [URL], to order: [URL]) {
    // Keep membership for a removed URL so undo restores the same choice.
    // targets() always intersects with the files that actually remain.
    guard let preview else { self.preview = order.first; return }
    guard !order.contains(preview) else { return }
    let index = old.firstIndex(of: preview) ?? 0
    self.preview = order.indices.contains(index) ? order[index] : order.last
  }

  /// Each row includes the gap beneath it. Leaving the list cancels reordering.
  static let rowHeight: CGFloat = 56
  static let listWidth: CGFloat = 210
  static func destination(_ point: CGPoint, count: Int) -> Int? {
    guard point.x >= 0, point.x < listWidth, point.y >= 0, point.y < CGFloat(count) * rowHeight
    else { return nil }
    return Int(point.y / rowHeight)
  }
}
