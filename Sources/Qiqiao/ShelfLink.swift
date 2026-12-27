import Foundation
import Security

/// Name generated content once, at intake. Reordering never changes its number
/// and a real file is never renamed just because its name looks like a UUID.
struct ShelfFileNames: Sendable {
  private var labels: [URL: String] = [:]

  init(_ files: [URL] = [], accesses: [URL: ShelfAccess] = [:]) {
    guard !accesses.isEmpty else { return }
    for (index, url) in files.enumerated() {
      guard let access = accesses[url] ?? accesses[url.standardizedFileURL], access.owns(url) else { continue }
      if let shot = access.sealedShot {
        let title = "截图 \(index + 1)"
        labels[url] = title
        labels[shot.url] = title
        continue
      }
      switch access.content {
      case .png: labels[url] = "图片 \(index + 1)"
      case .link: labels[url] = "链接 \(index + 1)"
      case .text: labels[url] = "文字 \(index + 1)"
      case nil: labels[url] = url.lastPathComponent
      }
    }
  }

  func title(_ file: URL) -> String { labels[file] ?? file.lastPathComponent }

  // Only the expanded list previews text and link hosts. Hover, delivery
  // and error messages keep the generic name, never the scratch filename.
  func rowTitle(_ file: URL, content: ShelfContent?) -> String {
    if let content, case .png = content { return title(file) }
    return content?.title ?? title(file)
  }

  func hint(_ file: URL) -> String { labels[file] ?? file.path }
  func stem(_ file: URL) -> String {
    if let label = labels[file], label != file.lastPathComponent { return label }
    return file.deletingPathExtension().lastPathComponent
  }
}

// A scope lives as long as the shelf entry or a pending export/save using it.
final class ShelfAccess: Sendable {
  private let url: URL
  private let scratch: ShelfScratch?
  private let promise: ShelfPromiseDirectory?
  // The shelf can be renamed, moved or reopened independently of a capture
  // session. Never treat replacement bytes at the old path as a reviewed shot.
  let sealedShot: ShelfImageInput?
  var captureUnchanged: Bool {
    guard let sealedShot else { return true }
    return (try? sealedShot.verify()) != nil
  }
  var isPromised: Bool { promise != nil }
  let content: ShelfContent?
  var contentBytes: Int { scratch?.byteCount ?? 0 }

  private init(scratch: ShelfScratch, content: ShelfContent) {
    self.url = scratch.url.standardizedFileURL
    self.scratch = scratch
    self.promise = nil
    self.sealedShot = nil
    self.content = scratch.normalizedPNG.map(ShelfContent.png) ?? content
  }

  static func materialize(_ content: ShelfContent) throws -> (url: URL, access: ShelfAccess) {
    let access = ShelfAccess(scratch: try ShelfScratch(content), content: content)
    return (access.url, access)
  }

  private init(file: URL, directory: ShelfPromiseDirectory, shot: ShelfImageInput? = nil) {
    url = file.standardizedFileURL
    scratch = nil
    content = nil
    promise = directory
    sealedShot = shot
  }

  static func capture(_ file: URL, in directory: ShelfPromiseDirectory) throws -> ShelfAccess {
    _ = try directory.check(file)
    let input = ShelfImageInput(file)
    try input.verify()
    return ShelfAccess(file: file, directory: directory, shot: input)
  }

  static func promised(_ file: URL, in directory: ShelfPromiseDirectory) throws -> ShelfAccess {
    _ = try directory.check(file)
    return ShelfAccess(file: file, directory: directory)
  }

  func owns(_ file: URL) -> Bool {
    (scratch != nil || isPromised) && file.standardizedFileURL == url
  }

  static func insideContainer(_ url: URL) -> Bool {
    let path = url.resolvingSymlinksInPath().path
    return [URL(fileURLWithPath: NSHomeDirectory()), FileManager.default.temporaryDirectory]
      .contains { path.hasPrefix($0.resolvingSymlinksInPath().path + "/") }
  }

  // A pasteboard grant can make a file readable without attaching a scope
  // to its URL. Acquire a separate read-only scope before the sender leaves.
  // The transient bookmark is never written to disk here.
  static func intake(_ url: URL) throws -> ShelfAccess? {
    if let direct = ShelfAccess(url) { return direct }
    guard AppEnvironment.sandboxed, !insideContainer(url) else { return nil }
    guard let resolved = (try? ShelfLink.make(url))?.resolve(),
      resolved.url.standardizedFileURL.path == url.standardizedFileURL.path,
      let access = resolved.access
    else { throw CocoaError(.fileReadNoPermission) }
    return access
  }

  init?(_ url: URL) {
    guard url.startAccessingSecurityScopedResource() else { return nil }
    self.url = url
    self.scratch = nil
    self.promise = nil
    self.sealedShot = nil
    self.content = nil
  }
  deinit {
    if let promise {
      promise.discard(url)
    } else if scratch == nil {
      url.stopAccessingSecurityScopedResource()
    }
  }
}
struct ShelfLink: Codable, Sendable {
  let url: URL
  let bookmark: Data?
  let scoped: Bool?
  var content: ShelfContent? = nil
  static let sandboxed = AppEnvironment.sandboxed
  // Run path resolution on the storage worker, never while snapshotting the UI.
  static func referencesPromise(_ url: URL) -> Bool {
    ShelfPromiseDirectory.contains(url)
      || (url.isFileURL && ShelfPromiseDirectory.contains(url.resolvingSymlinksInPath()))
  }

  static func make(_ url: URL) throws -> ShelfLink {
    guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
    guard !referencesPromise(url) else { throw CocoaError(.fileReadNoPermission) }
    let options: URL.BookmarkCreationOptions =
      sandboxed ? [.withSecurityScope, .securityScopeAllowOnlyReadAccess] : []
    let data = try url.bookmarkData(
      options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
    return ShelfLink(url: url, bookmark: data, scoped: sandboxed)
  }
  struct Resolution: Sendable {
    let url: URL
    let access: ShelfAccess?
    let refresh: Bool
  }
  func resolve() -> Resolution? {
    guard let bookmark else { return nil }
    var options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
    if scoped == true { options.insert(.withSecurityScope) }
    var stale = false
    guard
      let file = try? URL(
        resolvingBookmarkData: bookmark, options: options, relativeTo: nil,
        bookmarkDataIsStale: &stale),
      file.isFileURL
    else { return nil }
    let access = ShelfAccess(file)
    guard !Self.sandboxed || access != nil || ShelfAccess.insideContainer(file),
      FileManager.default.isReadableFile(atPath: file.path)
    else { return nil }
    return Resolution(
      url: file, access: access,
      refresh: stale || file.path != url.path || (Self.sandboxed && scoped != true))
  }
}

enum AppEnvironment {
  // Store builds always follow the restricted paths. Signature validation is
  // independent and must still verify the actual entitlement on both slices.
  #if QIQIAO_STORE
    static let sandboxed = true
  #else
    static let sandboxed: Bool = {
      guard let task = SecTaskCreateFromSelf(nil) else { return false }
      return SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil)
        as? Bool == true
    }()
  #endif
}

struct ShelfLayout: Codable, Sendable, Equatable {
  struct Item: Codable, Sendable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var pinned: Bool
    var list: Bool?
    var color: Int
    var urls: [URL]
  }
  var items: [Item]
  var selected: UUID

  var files: [URL] {
    var seen = Set<URL>()
    var result = [URL]()
    for item in items {
      for url in item.urls where seen.insert(url).inserted { result.append(url) }
    }
    return result
  }

  static func valid(_ layout: Self, files: [URL]) -> Bool {
    guard (1...32).contains(layout.items.count) else { return false }
    var ids = Set<UUID>()
    var names = Set<String>()
    for item in layout.items {
      guard ids.insert(item.id).inserted, (1...32).contains(item.name.count),
        item.name.utf8.count <= 256,
        item.name == item.name.trimmingCharacters(in: .whitespacesAndNewlines),
        item.name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
        names.insert(item.name.lowercased()).inserted, (0...5).contains(item.color),
        item.urls.allSatisfy(\.isFileURL), Set(item.urls).count == item.urls.count
      else { return false }
    }
    return ids.contains(layout.selected) && layout.files == files
  }

  // A move may collapse several original references into one resolved URL.
  // Keep the first occurrence independently in each shelf.
  mutating func remap(_ resolved: [URL: URL]) {
    for index in items.indices {
      var seen = Set<URL>()
      items[index].urls = items[index].urls.compactMap {
        let url = resolved[$0] ?? $0
        return seen.insert(url).inserted ? url : nil
      }
    }
  }
}
