import AppKit
import UniformTypeIdentifiers

enum ShelfInput: Sendable, Equatable {
  case file(URL)
  case content(ShelfContent)
  case promise(Int)
  // Only the live, in-process dragging source can supply a capture revision.
  case capture(ShelfImageInput)
}

// AppKit receivers are not Sendable. Only a slot index reaches the decoder.
@MainActor final class ShelfPromiseSource {
  let receivers: [NSFilePromiseReceiver]

  init(_ receiver: NSFilePromiseReceiver) {
    receivers = [receiver]
  }
}

struct ShelfCapturedBatch: Sendable {
  fileprivate enum Part: Sendable {
    case file(URL)
    case promise(Int)
    case image(Data)
    case link(Data)
    case text(Data)
  }

  fileprivate static let limit = 16 * 1024 * 1024
  fileprivate let parts: [Part]
  let promises: [ShelfPromiseSource]
  let files: [URL]?
  let byteCount: Int

  // Preserve grants while images decode or a promise provider is still writing.
  func retainFiles(using existing: [URL: ShelfAccess]) throws -> [URL: ShelfAccess] {
    var retained = existing
    for case .file(let url) in parts {
      let key = url.standardizedFileURL
      if retained[key] == nil {
        retained[key] = try ShelfAccess.intake(url)
      }
    }
    return retained
  }

  // Only immutable bytes and security-scoped URLs cross the actor boundary.
  @concurrent func decode() async throws -> [ShelfInput] {
    try Task.checkCancellation()
    if let files { return files.map(ShelfInput.file) }
    var result: [ShelfInput] = []
    var remaining = Self.limit
    for part in parts {
      try Task.checkCancellation()
      let content: ShelfContent
      switch part {
      case .file(let url):
        remaining -= url.absoluteString.utf8.count
        guard remaining >= 0 else { throw ShelfIntakeError.unavailable }
        result.append(.file(url))
        continue
      case .promise(let index):
        result.append(.promise(index))
        continue
      case .image(let data):
        content = try ShelfContent.image(data)
      case .link(let data):
        content = try Self.string(data, explicitLink: true)
      case .text(let data):
        content = try Self.string(data, explicitLink: false)
      }
      switch content {
      case .text(let text): remaining -= text.utf8.count
      case .link(let url): remaining -= url.absoluteString.utf8.count
      case .png(let data): remaining -= data.count
      }
      guard remaining >= 0 else { throw ShelfIntakeError.unavailable }
      result.append(.content(content))
    }
    try Task.checkCancellation()
    return result
  }

  private static func string(_ data: Data, explicitLink: Bool) throws -> ShelfContent {
    guard data.count <= ShelfContent.textLimit, !data.contains(0),
      let text = String(data: data, encoding: .utf8)
    else { throw ShelfIntakeError.unavailable }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw ShelfIntakeError.unavailable }
    let prefix = trimmed.prefix(32).lowercased()
    let linkLike =
      ["file:", "data:", "javascript:", "vbscript:"]
      .contains { prefix.hasPrefix($0) }
      || (!trimmed.contains(where: { $0.isWhitespace })
        && (prefix.hasPrefix("https:") || prefix.hasPrefix("http:")
          || prefix.range(of: "^[a-z][a-z0-9+.-]*://", options: .regularExpression) != nil))
    let content: ShelfContent
    if explicitLink || linkLike {
      guard !trimmed.contains(where: { $0.isWhitespace }),
        let url = URL(string: trimmed)
      else { throw ShelfIntakeError.unavailable }
      content = .link(url)
    } else {
      content = .text(text)
    }
    try content.validate()
    return content
  }
}

@MainActor enum ShelfContentBoard {
  private static let images: [NSPasteboard.PasteboardType] = [
    .png, .tiff, .init(UTType.jpeg.identifier), .init(UTType.heic.identifier),
    .init(UTType.heif.identifier), .init(UTType.gif.identifier), .init(UTType.bmp.identifier),
    .init(UTType.webP.identifier), .init("public.avif"),
  ]
  private static let promiseTypes = NSFilePromiseReceiver.readableDraggedTypes.map {
    NSPasteboard.PasteboardType($0)
  }.filter { $0 != .fileURL && $0 != .URL && $0 != .string }
  static let types: [NSPasteboard.PasteboardType] =
    [.fileURL] + promiseTypes + images + [.URL, .string]

  // Reject unsupported image representations even when a sender supplies fallback text.
  private static func preferred(_ item: NSPasteboardItem) -> NSPasteboard.PasteboardType? {
    let offered = item.types
    if offered.contains(.fileURL) { return .fileURL }
    if let promise = promiseTypes.first(where: offered.contains) { return promise }
    // Incomplete legacy promises cannot be accepted via their fallback string.
    if offered.contains(.init("com.apple.pasteboard.promised-file-url")) { return nil }
    if let image = images.first(where: offered.contains) { return image }
    if offered.contains(where: { UTType($0.rawValue)?.conforms(to: .image) == true }) { return nil }
    if offered.contains(.URL) { return .URL }
    return offered.contains(.string) ? .string : nil
  }

  private static func inspect(_ board: NSPasteboard, scope: ClipRecordingScope = ClipRecordingScope.active) throws -> [(
    NSPasteboardItem, NSPasteboard.PasteboardType
  )] {
    guard let items = board.pasteboardItems, !items.isEmpty else {
      throw ShelfIntakeError.unavailable
    }
    guard items.allSatisfy({ Clip.allowsTags($0.types.map(\.rawValue), scope: scope) }) else {
      throw ShelfIntakeError.protected
    }
    return try items.map { item in
      guard let type = preferred(item), items.count <= 32 || type == .fileURL else {
        throw ShelfIntakeError.unavailable
      }
      return (item, type)
    }
  }

  enum Kind { case files, content }

  static func kind(_ board: NSPasteboard) -> Kind? {
    let version = board.changeCount
    guard let items = try? inspect(board), version == board.changeCount else { return nil }
    return items.allSatisfy { $0.1 == .fileURL } ? .files : .content
  }

  static func canRead(_ board: NSPasteboard) -> Bool {
    kind(board) != nil
  }

  // Check the offer's shape without asking a provider for its data. A filename,
  // UTI or pasteboard tag alone can never turn an external promise into a shot.
  static func matches(_ board: NSPasteboard, local source: Shelf) -> Bool {
    guard let items = try? inspect(board), items.count == source.urls.count else { return false }
    return zip(items, source.urls).allSatisfy { item, url in
      source.accesses[url]?.sealedShot == nil ? item.1 == .fileURL : promiseTypes.contains(item.1)
    }
  }

  static let serviceTypes: [NSPasteboard.PasteboardType] = [
    .string, .URL, .png, .tiff, .init(UTType.jpeg.identifier),
  ]

  static func capture(_ board: NSPasteboard, selectionOnly: Bool = false) throws -> ShelfCapturedBatch {
    let version = board.changeCount
    let items = try inspect(board)
    // Do not request data or materialize file promises for a selection service.
    if selectionOnly {
      guard items.count <= 32, items.allSatisfy({ serviceTypes.contains($0.1) }) else {
        throw ShelfIntakeError.unavailable
      }
    }
    let count = items.filter { $0.1 == .fileURL }.count
    if count == items.count {
      let files = try ShelfIntake.files(from: board)
      guard board.changeCount == version else { throw ShelfIntakeError.changed }
      return ShelfCapturedBatch(parts: [], promises: [], files: files, byteCount: 0)
    }

    // Read native objects together in board order. A concrete file URL takes
    // precedence over any auxiliary promise representation on the same item.
    let promised = items.filter { promiseTypes.contains($0.1) }.count
    var objects: [Any] = []
    if count + promised > 0 {
      let classes: [AnyClass] =
        promised == 0 ? [NSURL.self] : [NSURL.self, NSFilePromiseReceiver.self]
      guard
        let native = board.readObjects(
          forClasses: classes, options: [.urlReadingFileURLsOnly: true]),
        native.count == count + promised
      else { throw ShelfIntakeError.unavailable }
      objects = native
    }
    var iterator = objects.makeIterator()
    var promises: [ShelfPromiseSource] = []
    var bytes = 0
    var parts: [ShelfCapturedBatch.Part] = []
    for (item, type) in items {
      guard board.changeCount == version else { throw ShelfIntakeError.changed }
      if type == .fileURL {
        guard let url = iterator.next() as? URL, ShelfIntake.local(url) else {
          throw ShelfIntakeError.unavailable
        }
        bytes += url.absoluteString.utf8.count
        parts.append(.file(url))
      } else if promiseTypes.contains(type) {
        guard let receiver = iterator.next() as? NSFilePromiseReceiver else {
          throw ShelfIntakeError.unavailable
        }
        parts.append(.promise(promises.count))
        promises.append(ShelfPromiseSource(receiver))
      } else {
        guard let data = item.data(forType: type), !data.isEmpty else {
          throw ShelfIntakeError.unavailable
        }
        bytes += data.count
        switch type {
        case .URL: parts.append(.link(data))
        case .string: parts.append(.text(data))
        default: parts.append(.image(data))
        }
      }
      guard bytes <= ShelfCapturedBatch.limit else { throw ShelfIntakeError.unavailable }
    }
    guard board.changeCount == version else { throw ShelfIntakeError.changed }
    return ShelfCapturedBatch(parts: parts, promises: promises, files: nil, byteCount: bytes)
  }
}
