import CryptoKit
import Darwin
import Foundation

final class MouseOpenAccess: Sendable {
  let url: URL
  fileprivate let scoped: Bool

  fileprivate init(_ url: URL) {
    self.url = url
    scoped = url.startAccessingSecurityScopedResource()
  }

  deinit {
    if scoped { url.stopAccessingSecurityScopedResource() }
  }
}

struct MouseOpenTarget: Codable, Sendable, Equatable {
  enum Kind: String, Codable, Sendable { case application, document, folder }

  let kind: Kind
  let name: String
  private let identity: Identity
  private let bookmark: Data
  private let checksum: Data
  private let scoped: Bool

  private struct Identity: Codable, Sendable, Equatable {
    let volume: UUID
    let inode: UInt64
    let created: Int64
    let nanos: Int
    let pathHash: Data
    let bundle: String?
  }

  private enum Failure: LocalizedError {
    case unsupported, changed, access

    var errorDescription: String? {
      switch self {
      case .unsupported: "请选择本机应用、普通文件夹或支持的文档、图片、音视频文件"
      case .changed: "目标已移动、替换或授权过期，请重新选择"
      case .access: "无法访问目标，请重新选择并授权"
      }
    }
  }

  private static let documents: Set<String> = [
    "txt", "md", "markdown", "csv", "tsv", "log", "json", "rtf", "pdf", "epub",
    "docx", "xlsx", "pptx", "pages", "numbers", "key", "odt", "ods", "odp",
    "png", "jpg", "jpeg", "heic", "heif", "webp", "avif", "gif", "tif", "tiff", "bmp",
    "mp3", "wav", "flac", "aiff", "aif", "m4a", "aac", "ogg",
    "mp4", "m4v", "mov", "mkv", "avi", "webm",
  ]

  private static func validComponent(_ text: String) -> Bool {
    !text.isEmpty && text != "." && text != ".." && text.utf8.count <= 1024
      && !text.contains("/") && !text.contains(":")
      && text == text.trimmingCharacters(in: .whitespacesAndNewlines)
      && text.rangeOfCharacter(from: .controlCharacters) == nil
  }

  private static func validBundle(_ value: String) -> Bool {
    (1...255).contains(value.utf8.count) && !value.hasPrefix(".") && !value.hasSuffix(".")
      && !value.lowercased().hasPrefix("local.qiqiao.")
      && !value.contains("..") && value.utf8.allSatisfy {
        switch $0 {
        case 48...57, 65...90, 97...122, 45, 46, 95: true
        default: false
        }
      }
  }

  // Called during preference decoding, including on the event path. Never resolve a bookmark here.
  var valid: Bool {
    guard Self.validComponent(name), (1...32768).contains(bookmark.count),
      checksum == Data(SHA256.hash(data: bookmark)),
      identity.inode > 0, (0..<1_000_000_000).contains(identity.nanos),
      identity.pathHash.count == 32 else { return false }
    let ext = (name as NSString).pathExtension.lowercased()
    switch kind {
    case .application:
      guard let id = identity.bundle else { return false }
      return ext == "app" && Self.validBundle(id)
    case .document: return identity.bundle == nil && Self.documents.contains(ext)
    case .folder: return identity.bundle == nil && ext != "app"
    }
  }

  static func capture(_ url: URL, kind: Kind) throws -> Self {
    try Task.checkCancellation()
    let path = try localPath(url)
    let grant = MouseOpenAccess(url)
    defer { withExtendedLifetime(grant) {} }
    let identity = try inspect(path, kind: kind)
    let scoped = AppEnvironment.sandboxed && !ShelfAccess.insideContainer(url)
    let options: URL.BookmarkCreationOptions =
      scoped ? [.withSecurityScope, .securityScopeAllowOnlyReadAccess] : []
    let source = scoped ? url : URL(fileURLWithPath: path, isDirectory: kind != .document)
    let bookmark = try source.bookmarkData(
      options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
    let target = Self(kind: kind, name: url.lastPathComponent, identity: identity,
                      bookmark: bookmark, checksum: Data(SHA256.hash(data: bookmark)), scoped: scoped)
    guard target.valid else { throw Failure.unsupported }
    // Refuse unusable grants and races between inspection and bookmark creation.
    _ = try target.resolve()
    return target
  }

  func resolve() throws -> MouseOpenAccess {
    try Task.checkCancellation()
    guard valid else { throw Failure.unsupported }
    var options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
    if scoped { options.insert(.withSecurityScope) }
    var stale = false
    let url = try URL(resolvingBookmarkData: bookmark, options: options, relativeTo: nil,
                      bookmarkDataIsStale: &stale)
    guard !stale, url.lastPathComponent == name else { throw Failure.changed }
    let path = try Self.localPath(url)
    guard Self.digest(path) == identity.pathHash else { throw Failure.changed }
    let grant = MouseOpenAccess(url)
    if scoped {
      guard grant.scoped else { throw Failure.access }
    } else if AppEnvironment.sandboxed && !ShelfAccess.insideContainer(url) {
      throw Failure.access
    }
    guard try Self.inspect(path, kind: kind) == identity else { throw Failure.changed }
    try Task.checkCancellation()
    return grant
  }

  private static func localPath(_ url: URL) throws -> String {
    let path = url.path
    let encoded = url.path(percentEncoded: true)
    guard url.isFileURL, url.host?.isEmpty != false, url.user == nil, url.password == nil,
      url.port == nil, url.query == nil, url.fragment == nil, path.hasPrefix("/"),
      !path.utf8.contains(0), !encoded.lowercased().contains("%2f"),
      let decoded = encoded.removingPercentEncoding,
      decoded == path || (url.hasDirectoryPath && decoded == path + "/"),
      !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
      validComponent(url.lastPathComponent)
    else { throw Failure.unsupported }
    return path.hasPrefix("/tmp/") || path.hasPrefix("/var/") ? "/private" + path : path
  }

  private static func digest(_ path: String) -> Data {
    Data(SHA256.hash(data: Data(path.precomposedStringWithCanonicalMapping.utf8)))
  }

  private static func inspect(_ path: String, kind: Kind) throws -> Identity {
    let directory = kind != .document
    let url = URL(fileURLWithPath: path, isDirectory: directory)
    let fd = try openChecked(path, directory: directory)
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw Failure.access }
    let values = try url.resourceValues(forKeys: [
      .volumeIsLocalKey, .volumeUUIDStringKey, .isAliasFileKey, .isPackageKey, .isApplicationKey,
    ])
    guard values.volumeIsLocal == true, let uuid = values.volumeUUIDString,
      let volume = UUID(uuidString: uuid), values.isAliasFile == false else {
      throw Failure.unsupported
    }
    var bundle: String?
    switch kind {
    case .application:
      guard url.pathExtension.lowercased() == "app", values.isApplication == true else {
        throw Failure.unsupported
      }
      bundle = try applicationID(path)
    case .folder:
      guard values.isPackage == false, values.isApplication != true,
        url.pathExtension.lowercased() != "app" else { throw Failure.unsupported }
    case .document:
      guard documents.contains(url.pathExtension.lowercased()), values.isApplication != true,
        info.st_nlink == 1, info.st_mode & 0o111 == 0 else { throw Failure.unsupported }
      var bytes = [UInt8](repeating: 0, count: 4)
      let binaryHeaders: [[UInt8]] = [
        [0xfe, 0xed, 0xfa, 0xce], [0xfe, 0xed, 0xfa, 0xcf],
        [0xca, 0xfe, 0xba, 0xbe], [0xca, 0xfe, 0xba, 0xbf],
      ]
      guard pread(fd, &bytes, 4, 0) >= 0,
        !bytes.starts(with: [35, 33]), !bytes.starts(with: [77, 90]),
        !bytes.starts(with: [0x7f, 69, 76, 70]),
        !binaryHeaders.contains(where: {
          bytes == $0 || bytes.elementsEqual($0.reversed())
        })
      else { throw Failure.unsupported }
    }
    var end = stat()
    guard lstat(path, &end) == 0, end.st_dev == info.st_dev, end.st_ino == info.st_ino,
      end.st_ctimespec.tv_sec == info.st_ctimespec.tv_sec,
      end.st_ctimespec.tv_nsec == info.st_ctimespec.tv_nsec else { throw Failure.changed }
    return Identity(volume: volume, inode: info.st_ino, created: Int64(info.st_birthtimespec.tv_sec),
                    nanos: info.st_birthtimespec.tv_nsec, pathHash: digest(path), bundle: bundle)
  }

  private static func openChecked(_ path: String, directory: Bool) throws -> Int32 {
    var before = stat()
    guard lstat(path, &before) == 0, before.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
      before.st_flags & UInt32(SF_DATALESS) == 0 else { throw Failure.unsupported }
    let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC)
    guard fd >= 0 else { throw Failure.access }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_dev == before.st_dev, info.st_ino == before.st_ino,
      info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
      info.st_flags & UInt32(SF_DATALESS) == 0 else {
      close(fd)
      throw Failure.unsupported
    }
    return fd
  }

  private static func applicationID(_ path: String) throws -> String {
    // Read fresh metadata, since Bundle(url:) can cache the old Info.plist across updates.
    let fd = try openChecked(path + "/Contents/Info.plist", directory: false)
    let plist = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? plist.close() }
    let limit = 4 * 1024 * 1024
    guard let data = try plist.read(upToCount: limit + 1), data.count <= limit,
      let fields = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
      fields["CFBundlePackageType"] as? String == "APPL",
      let id = fields["CFBundleIdentifier"] as? String, validBundle(id),
      id.lowercased() != Bundle.main.bundleIdentifier?.lowercased(),
      let executable = fields["CFBundleExecutable"] as? String, validComponent(executable)
    else { throw Failure.unsupported }
    let binary = path + "/Contents/MacOS/" + executable
    let code = try openChecked(binary, directory: false)
    defer { close(code) }
    let url = URL(fileURLWithPath: binary, isDirectory: false)
    // An app-scoped read grant does not authorize direct execution by this process.
    // Check the opened file's metadata and leave launch authorization to NSWorkspace.
    var before = stat()
    var after = stat()
    guard fstat(code, &before) == 0, before.st_mode & 0o111 != 0,
      let architectures = CFBundleCopyExecutableArchitecturesForURL(url as CFURL),
      CFArrayGetCount(architectures) > 0,
      lstat(binary, &after) == 0, before.st_dev == after.st_dev, before.st_ino == after.st_ino,
      before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
      before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw Failure.unsupported }
    return id
  }
}
