import AppKit

@MainActor struct ShotClipboard {
  enum Result { case copied, changed, failed }
  private let board: NSPasteboard
  let original: Int
  init(_ board: NSPasteboard) {
    self.board = board
    original = board.changeCount
  }

  func commit(_ png: Data) -> Result {
    guard !png.isEmpty, !Task.isCancelled else { return .failed }
    guard board.changeCount == original else { return .changed }
    let version = board.clearContents()
    guard board.setData(png, forType: .png) else { return .failed }
    return board.changeCount == version ? .copied : .changed
  }
}
