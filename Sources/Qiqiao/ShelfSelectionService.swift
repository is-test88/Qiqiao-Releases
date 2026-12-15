import AppKit

extension Host {
  @objc func addContentToShelf(
    _ board: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
  ) {
    error.pointee = submitSelection(board, service: .current)
  }

  @objc func newShelfWithContent(
    _ board: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
  ) {
    error.pointee = submitSelection(board, service: .new)
  }

  private func submitSelection(_ board: NSPasteboard, service: ShelfService) -> NSString? {
    guard panel.attachedSheet == nil, NSApp.modalWindow == nil else {
      return ShelfIntakeError.busy.rawValue as NSString
    }
    if let error = model.receiveServiceContent(board, service: service) {
      return error as NSString
    }
    show()
    return nil
  }
}
