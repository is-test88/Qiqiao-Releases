import Darwin
import Foundation

enum ShelfTextFile {
  private static let limit = 1024 * 1024
  private static let extensions: Set<String> = [
    "txt", "md", "markdown", "csv", "tsv", "log", "json", "rtf",
  ]

  // Used while building menus. Do not touch the file or request access here.
  static func supports(_ url: URL) -> Bool {
    guard url.isFileURL, url.host?.isEmpty != false || url.host?.lowercased() == "localhost",
      url.user == nil, url.password == nil, url.port == nil,
      url.query == nil, url.fragment == nil, !url.hasDirectoryPath,
      extensions.contains(url.pathExtension.lowercased())
    else { return false }
    let path = url.path
    let encoded = url.path(percentEncoded: true)
    return path.hasPrefix("/") && !path.utf8.contains(0)
      && !url.pathComponents.contains("..")
      && !encoded.lowercased().contains("%2f") && encoded.removingPercentEncoding == path
  }

  static func read(_ url: URL) throws -> Data {
    try read(url, afterRead: {})
  }

  // The hook lets tests replace or edit a file exactly before the final verification.
  static func read(_ url: URL, afterRead: () throws -> Void) throws -> Data {
    try Task.checkCancellation()
    guard supports(url) else { throw POSIXError(.EINVAL) }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }

    // Expand only the system aliases used by temporary and sandbox directories.
    let raw = url.path
    let path = raw.hasPrefix("/var/") || raw.hasPrefix("/tmp/") ? "/private" + raw : raw
    let initial = try revision(path)
    let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
    guard fd >= 0 else { throw failure() }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }

    func verify() throws {
      var opened = stat()
      guard fstat(fd, &opened) == 0 else { throw failure() }
      guard matches(initial, opened), try matches(initial, revision(path)) else {
        throw POSIXError(.ESTALE)
      }
    }

    let location = URL(fileURLWithPath: path, isDirectory: false)
    guard try location.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true else {
      throw POSIXError(.EXDEV)
    }
    try verify()
    try Task.checkCancellation()
    let bytes = try file.read(upToCount: limit + 1) ?? Data()
    guard bytes.count == initial.st_size else { throw POSIXError(.ESTALE) }
    try afterRead()
    try verify()
    try Task.checkCancellation()
    return bytes
  }

  private static func revision(_ path: String) throws -> stat {
    var info = stat()
    guard lstat(path, &info) == 0 else { throw failure() }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_flags & UInt32(SF_DATALESS) == 0,
      info.st_size >= 0 else { throw POSIXError(.EINVAL) }
    guard info.st_size <= limit else { throw POSIXError(.EFBIG) }
    return info
  }

  private static func failure() -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }

  private static func matches(_ a: stat, _ b: stat) -> Bool {
    a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size
      && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec
      && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec
      && a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec
      && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
  }
}
