import Darwin
import Foundation

enum CycleProfileFile {
  // Capture this synchronously when NSSavePanel returns, before scheduling the write.
  struct Destination: Sendable {
    fileprivate let url: URL
    fileprivate let expected: Revision?
  }

  fileprivate struct Revision: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modified: DateStamp
    let changed: DateStamp

    struct DateStamp: Equatable, Sendable {
      let seconds: time_t
      let nanos: Int
      init(_ time: timespec) {
        seconds = time.tv_sec
        nanos = time.tv_nsec
      }
    }

    init(_ info: stat) throws {
      guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
        info.st_size >= 0, info.st_size <= CycleProfile.maxBytes
      else { throw POSIXError(.EINVAL) }
      device = info.st_dev
      inode = info.st_ino
      size = info.st_size
      modified = DateStamp(info.st_mtimespec)
      changed = DateStamp(info.st_ctimespec)
    }

    // A rename changes ctime but must preserve the rest of the revision.
    func matchesMoved(_ other: Revision?) -> Bool {
      guard let other else { return false }
      return device == other.device && inode == other.inode && size == other.size
        && modified == other.modified
    }

    static func at(_ path: String) throws -> Self? {
      var info = stat()
      guard lstat(path, &info) == 0 else {
        if errno == ENOENT { return nil }
        throw failure()
      }
      return try Self(info)
    }

    static func opened(_ fd: Int32, path: String) throws -> Self {
      var info = stat()
      guard fstat(fd, &info) == 0 else { throw failure() }
      let revision = try Self(info)
      // Query only locality, never disk capacity. Bind the URL check to the open file.
      guard try at(path) == revision else { throw POSIXError(.ESTALE) }
      let url = URL(fileURLWithPath: path, isDirectory: false)
      guard try url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true
      else { throw POSIXError(.EXDEV) }
      guard try at(path) == revision else { throw POSIXError(.ESTALE) }
      return revision
    }
  }

  static func read(_ url: URL) throws -> CycleProfile {
    try access(url) { path in
      guard let before = try Revision.at(path), before.size > 0 else { throw POSIXError(.EINVAL) }
      let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
      guard fd >= 0 else { throw failure() }
      let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      defer { try? file.close() }
      guard try Revision.opened(fd, path: path) == before,
        let data = try file.read(upToCount: CycleProfile.maxBytes + 1),
        data.count == before.size, try Revision.at(path) == before
      else { throw POSIXError(.ESTALE) }
      return try CycleProfile.decode(data)
    }
  }

  static func destination(_ url: URL) throws -> Destination {
    try access(url) { Destination(url: url, expected: try Revision.at($0)) }
  }

  static func write(_ profile: CycleProfile, to url: URL) throws {
    try write(profile, to: destination(url))
  }

  static func write(_ profile: CycleProfile, to destination: Destination) throws {
    let data = try profile.encoded()
    guard !data.isEmpty, data.count <= CycleProfile.maxBytes else { throw POSIXError(.EFBIG) }
    try access(destination.url) { path in
      let expected = destination.expected
      guard try Revision.at(path) == expected else { throw POSIXError(.ESTALE) }
      // A save-panel grant need not allow sibling files. Request a private, same-volume
      // replacement directory instead. Never fall back to truncating the user's file.
      let folder = try FileManager.default.url(
        for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination.url,
        create: true)
      defer { rmdir(folder.path) }
      let stage = localPath(folder.appendingPathComponent(UUID().uuidString))
      let fd = open(stage, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW_ANY, 0o600)
      guard fd >= 0 else { throw failure() }
      let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      defer { try? file.close() }
      // Check the staging volume before placing any settings on it.
      let created: Revision
      do {
        created = try Revision.opened(fd, path: stage)
      } catch {
        unlink(stage)
        throw error
      }
      var discard: Revision? = created
      defer {
        if let discard, let remaining = try? Revision.at(stage),
          discard.device == remaining.device, discard.inode == remaining.inode
        {
          unlink(stage)
        }
      }
      try file.write(contentsOf: data)
      try file.synchronize()
      let ready = try Revision.opened(fd, path: stage)
      try file.close()
      try Task.checkCancellation()
      guard ready.size == data.count, try Revision.at(stage) == ready,
        try Revision.at(path) == expected
      else { throw POSIXError(.ESTALE) }
      guard let expected else {
        guard renamex_np(stage, path, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0
        else { throw failure() }
        discard = nil
        return
      }

      // Swap preserves the displaced entry until we verify it was the confirmed file.
      let swap = UInt32(RENAME_SWAP | RENAME_NOFOLLOW_ANY)
      guard renamex_np(stage, path, swap) == 0 else { throw failure() }
      discard = nil
      guard expected.matchesMoved(try? Revision.at(stage)) else {
        if ready.matchesMoved(try? Revision.at(path)), renamex_np(stage, path, swap) == 0 {
          discard = ready
        }
        throw POSIXError(.ESTALE)
      }
      discard = expected
    }
  }

  private static func access<T>(_ url: URL, _ body: (String) throws -> T) throws -> T {
    guard url.isFileURL, url.host?.isEmpty != false, url.user == nil, url.password == nil,
      url.port == nil, url.query == nil, url.fragment == nil, !url.hasDirectoryPath,
      url.path.hasPrefix("/"), url.pathExtension.lowercased() == "json",
      !url.pathComponents.contains(".."), !url.path.utf8.contains(0),
      url.path(percentEncoded: true).removingPercentEncoding == url.path
    else { throw POSIXError(.EINVAL) }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    return try body(localPath(url))
  }

  // Expand only macOS's known aliases, never resolve a user-chosen symlink.
  private static func localPath(_ url: URL) -> String {
    let path = url.path
    return path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
  }

  private static func failure() -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
}
