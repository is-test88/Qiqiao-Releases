import AppKit
import UniformTypeIdentifiers

@MainActor enum ShelfContentExport {
  static func copy(_ contents: [ShelfContent], to board: NSPasteboard) throws -> Int {
    for content in contents { try content.validate() }
    return try write(contents, to: board)
  }

  // ShelfScratch already validated and sanitized these bytes off the main actor.
  static func copy(_ urls: [URL], from shelf: Shelf, to board: NSPasteboard) throws -> Int {
    guard let contents = shelf.nativeContents(urls) else { throw ShelfIntakeError.unavailable }
    return try write(contents, to: board)
  }

  private static func write(_ contents: [ShelfContent], to board: NSPasteboard) throws -> Int {
    guard (1...32).contains(contents.count) else { throw ShelfIntakeError.unavailable }
    let original = board.changeCount
    var remaining = 16 * 1024 * 1024
    var items: [NSPasteboardItem] = []
    for content in contents {
      try Task.checkCancellation()
      let item = NSPasteboardItem()
      let ready: Bool
      switch content {
      case .text(let value):
        remaining -= value.utf8.count
        ready = item.setString(value, forType: .string)
      case .link(let url):
        let address = url.absoluteString
        remaining -= address.utf8.count * 2
        ready = item.setString(address, forType: .URL) && item.setString(address, forType: .string)
      case .png(let data):
        remaining -= data.count
        guard remaining >= 0 else { throw ShelfIntakeError.unavailable }
        ready = Clip.put(data, as: .png, on: item)
      }
      guard ready, remaining >= 0 else { throw CocoaError(.fileWriteUnknown) }
      items.append(item)
    }

    // Finish the entire batch before taking ownership. Never try to restore or
    // overwrite a newer external copy if the pasteboard changes during export.
    try Task.checkCancellation()
    guard original == board.changeCount else { throw ShelfIntakeError.changed }
    let version = board.clearContents()
    guard board.writeObjects(items), board.changeCount == version else {
      throw ShelfIntakeError.changed
    }
    return version
  }

  static func provider(_ access: ShelfAccess, url: URL) -> NSItemProvider {
    let item = NSItemProvider()
    guard access.owns(url), let content = access.content else { return item }
    item.suggestedName = url.lastPathComponent
    let type: UTType
    switch content {
    case .text(let value):
      item.registerObject(value as NSString, visibility: .all)
      type = .plainText
    case .link(let address):
      item.registerObject(address as NSURL, visibility: .all)
      item.registerObject(address.absoluteString as NSString, visibility: .all)
      type = UTType(filenameExtension: "webloc") ?? .data
    case .png:
      // A public.png file representation also serves public.png data requests.
      type = .png
    }
    // No open-in-place grant. Hold the shelf entry until the consumer has
    // copied its file, even if the user removed the card after starting the drag.
    item.registerFileRepresentation(
      forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all
    ) { completion in
      withExtendedLifetime(access) {
        guard access.owns(url) else {
          completion(nil, false, CocoaError(.fileReadNoPermission))
          return
        }
        completion(url, false, nil)
      }
      return nil
    }
    return item
  }
}
