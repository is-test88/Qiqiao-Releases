import AppKit

@MainActor struct ShotClipboard {
  enum Result { case copied, changed, failed }
  private let board: NSPasteboard
  let original: Int
  init(_ board: NSPasteboard, original: Int? = nil) {
    self.board = board
    self.original = original ?? board.changeCount
  }

  func commit(_ png: Data, didWrite: ((Int) -> Void)? = nil) -> Result {
    guard !png.isEmpty, !Task.isCancelled else { return .failed }
    guard board.changeCount == original else { return .changed }
    let version = board.clearContents()
    guard Clip.put(png, as: .png, on: board) else { return .failed }
    guard board.changeCount == version else { return .changed }
    didWrite?(version)
    return .copied
  }
}
