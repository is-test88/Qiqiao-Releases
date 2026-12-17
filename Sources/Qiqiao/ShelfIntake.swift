import AppKit

enum ShelfIntakeError: String, Error {
  case archive = "暂存架存档不可用，本批未加入，请先检查存档"
  case busy = "请先完成当前操作"
  case unavailable = "请在访达复制文件或文件夹后重试"
  case protected = "已跳过受保护的剪贴板内容"
  case changed = "剪贴板已变化，请重新粘贴"
}

@MainActor enum ShelfIntake {
  nonisolated static func local(_ url: URL) -> Bool {
    url.isFileURL && (url.host == nil || url.host == "" || url.host == "localhost")
      && url.path.hasPrefix("/") && !url.path.utf8.contains(0)
  }
  static func files(from board: NSPasteboard, scope: ClipRecordingScope = ClipRecordingScope.active) throws -> [URL] {
    let version = board.changeCount
    guard let items = board.pasteboardItems, !items.isEmpty else {
      throw ShelfIntakeError.unavailable
    }
    guard Clip.allowsTags(items.flatMap { $0.types.map(\.rawValue) }, scope: scope) else {
      throw ShelfIntakeError.protected
    }
    guard
      let urls = board.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
      !urls.isEmpty, urls.count == items.count,
      urls.allSatisfy(local)
    else { throw ShelfIntakeError.unavailable }
    guard board.changeCount == version else { throw ShelfIntakeError.changed }
    return urls
  }
}
extension Model {
  @discardableResult
  func pasteFiles(from board: NSPasteboard = .general) -> Bool {
    pasteFiles(from: board, to: .page(deck.selected))
  }

  @discardableResult
  func pasteFiles(from board: NSPasteboard = .general, to target: ShelfTarget) -> Bool {
    acceptShelfBoard(board, to: target, activate: true)
  }
}
extension Host {
  @objc func addFilesToShelf(
    _ board: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
  ) {
    error.pointee = performShelfService(.current, board: board)
  }

  @objc func newShelfWithFiles(
    _ board: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
  ) {
    error.pointee = performShelfService(.new, board: board)
  }

  private func performShelfService(_ service: ShelfService, board: NSPasteboard) -> NSString? {
    service.perform(model: model, board: board, show: { show() }) as NSString?
  }
}
