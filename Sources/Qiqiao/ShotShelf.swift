import Foundation

/// Only validated pixels may reach a recovery button, drag item or file
/// promise. Preserve byte identity for clean native captures. When ImageIO
/// supplied other metadata, rebuild the raster before creating a lease.
struct VerifiedShot: Sendable {
  let png: Data

  init(_ data: Data, isScroll: Bool = false) throws {
    guard data.count <= 512 << 20 else { throw ShelfIntakeError.unavailable }
    do { png = try ExportRasterAudit.checkedNativePNG(data, isScroll: isScroll) }
    catch is CancellationError { throw CancellationError() }
    catch { png = try ExportRasterAudit.cleanPNG(data, maximumBytes: 512 << 20) }
    guard png.count <= 512 << 20 else { throw ShelfIntakeError.unavailable }
  }
}

extension Model {
  // The app has already rendered a PNG. Hand off a temporary file instead
  // of re-decoding a potentially very tall image through the clipboard.
  func shelveScreenshot(_ png: Data, isScroll: Bool = false, feedback: @escaping @MainActor (String) -> Void) {
    guard !shelfArchiveBlocked else { feedback(ShelfIntakeError.archive.rawValue); return }
    guard !terminationPending, acceptsShelfFiles else { feedback("暂存架正忙，截图未加入"); return }
    guard png.count <= 512 * 1024 * 1024 else { feedback("截图超过 512 MiB，无法暂存"); return }
    let page = deck.selected
    let revision = shelfSelectionRevision
    contentPage = page
    contentTask = Task { [weak self] in
      defer { self?.contentTask = nil; self?.contentPage = nil }
      do {
        let item = try await Self.temporaryShot(png, isScroll: isScroll)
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
        feedback("已加入暂存架，请在退出前导出临时图片")
      } catch {
        if !Task.isCancelled { feedback("截图未加入暂存架，请检查可用空间") }
      }
    }
  }

  @concurrent static func temporaryShot(_ png: Data, isScroll: Bool = false) async throws -> Shelf {
    try Task.checkCancellation()
    return try await temporaryShot(VerifiedShot(png, isScroll: isScroll))
  }

  @concurrent static func temporaryShot(_ shot: VerifiedShot) async throws -> Shelf {
    try Task.checkCancellation()
    let png = shot.png
    let directory = try ShelfPromiseDirectory()
    let file = directory.url.appendingPathComponent("截图-\(UUID().uuidString.prefix(8)).png").standardizedFileURL
    try png.write(to: file, options: .atomic)
    var item = Shelf()
    item.urls = [file]
    let access = try ShelfAccess.capture(file, in: directory)
    guard let input = access.sealedShot else { throw ShelfIntakeError.unavailable }
    try input.verifyContents(of: png)
    item.accesses[file] = access
    return item
  }
}
