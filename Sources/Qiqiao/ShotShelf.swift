import Foundation

extension Model {
  // The app has already rendered a PNG. Hand off a temporary file instead
  // of re-decoding a potentially very tall image through the clipboard.
  func shelveScreenshot(_ png: Data, feedback: @escaping @MainActor (String) -> Void) {
    guard !shelfArchiveBlocked else { feedback(ShelfIntakeError.archive.rawValue); return }
    guard acceptsShelfFiles else { feedback("暂存架正忙，截图未加入"); return }
    guard png.count <= 512 * 1024 * 1024 else { feedback("截图超过 512 MiB，无法暂存"); return }
    let page = deck.selected
    let revision = shelfSelectionRevision
    contentPage = page
    contentTask = Task { [weak self] in
      defer { self?.contentTask = nil; self?.contentPage = nil }
      do {
        let item = try await Self.temporaryShot(png)
        try Task.checkCancellation()
        guard let self else { return }
        guard !shelfArchiveBlocked else { feedback(ShelfIntakeError.archive.rawValue); return }
        guard shelfAvailable, shelfSelectionRevision == revision, deck.selected == page else {
          feedback("暂存架状态已变化，截图未加入")
          return
        }
        try deck.appendWatched(item, to: page)
        dismissShelfIssue()
        floatShelf(page)
        feedback("已加入暂存架 · 临时图片请在退出前导出")
      } catch {
        if !Task.isCancelled { feedback("截图未加入暂存架，请检查可用空间") }
      }
    }
  }

  @concurrent private static func temporaryShot(_ png: Data) async throws -> Shelf {
    try Task.checkCancellation()
    guard png.starts(with: [0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10]) else { throw ShelfIntakeError.unavailable }
    let directory = try ShelfPromiseDirectory()
    let file = directory.url.appendingPathComponent("截图-\(UUID().uuidString.prefix(8)).png").standardizedFileURL
    try png.write(to: file, options: .atomic)
    var item = Shelf()
    item.urls = [file]
    item.accesses[file] = try ShelfAccess.promised(file, in: directory)
    return item
  }
}
