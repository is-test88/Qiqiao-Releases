import Darwin
import Foundation
import Synchronization

/// Only the shelf entry and outstanding file consumers own the lifetime of a copy.
final class ShelfScratch: Sendable {
  let url: URL
  let byteCount: Int
  let normalizedPNG: Data?
  private let lease: Lease
  private let name: String

  private static let shared = Pool(in: FileManager.default.temporaryDirectory)

  convenience init(_ content: ShelfContent) throws {
    try self.init(content, pool: Self.shared)
  }

  init(_ content: ShelfContent, pool: Pool) throws {
    let data = try content.encodedFile()
    let name = content.filename
    guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0)
    else { throw POSIXError(.EINVAL) }
    let lease = try pool.acquire()
    try lease.write(data, named: name)
    self.lease = lease
    self.name = name
    url = lease.url.appendingPathComponent(name, isDirectory: false)
    byteCount = data.count
    if case .png = content { normalizedPNG = data } else { normalizedPNG = nil }
  }

  deinit { lease.discard(name) }

  static func cleanExpired() { shared.cleanExpired() }
  static func cleanSession() { shared.cleanSession() }
  static func isTemporary(_ url: URL) -> Bool { shared.contains(url) }

  // One lock per live group, not one descriptor per file. A crash releases the lock
  // immediately. File ages cannot distinguish a dead process from a long-lived shelf.
  final class Pool: Sendable {
    private struct Current: Sendable { weak var lease: Lease? }
    private let current = Mutex(Current())
    private let root: URL

    init(in directory: URL) {
      root = directory.appendingPathComponent("Qiqiao-Shelf-v1", isDirectory: true)
    }

    func contains(_ url: URL) -> Bool {
      guard url.isFileURL else { return false }
      let path = root.standardizedFileURL.path
      let candidate = url.standardizedFileURL.path
      if candidate == path || candidate.hasPrefix(path + "/") { return true }
      let resolved = url.resolvingSymlinksInPath().path
      let base = root.resolvingSymlinksInPath().path
      return resolved == base || resolved.hasPrefix(base + "/")
    }

    func cleanSession() {
      guard let lease = current.withLock({ $0.lease }) else { return }
      Lease.eachName(in: lease.folder) { lease.discard($0) }
    }

    private func openRoot(create: Bool) -> Int32 {
      if create, mkdir(root.path, 0o700) != 0, errno != EEXIST { return -1 }
      let fd = open(root.path, Lease.flags)
      guard fd >= 0 else { return -1 }
      guard Lease.isPrivate(fd) else {
        close(fd)
        return -1
      }
      return fd
    }

    fileprivate func acquire() throws -> Lease {
      try current.withLock { state in
        if let lease = state.lease {
          guard lease.isCurrent else { throw POSIXError(.EACCES) }
          return lease
        }
        let base = openRoot(create: true)
        guard base >= 0 else { throw POSIXError(.EACCES) }
        defer { close(base) }
        let id = UUID().uuidString
        guard mkdirat(base, id, 0o700) == 0, let lease = Lease(root, base, id) else {
          throw POSIXError(.EACCES)
        }
        state.lease = lease
        return lease
      }
    }

    func cleanExpired() {
      let base = openRoot(create: false)
      guard base >= 0 else { return }
      defer { close(base) }
      Lease.eachName(in: base) { id in
        guard UUID(uuidString: id)?.uuidString == id, let lease = Lease(root, base, id)
        else { return }
        Lease.eachName(in: lease.folder) { lease.discard($0) }
      }
    }
  }

  fileprivate final class Lease: Sendable {
    static let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
    let url: URL
    let folder: Int32
    private let parent: Int32
    private let id: String

    static func isPrivate(_ fd: Int32) -> Bool {
      var s = stat()
      return fstat(fd, &s) == 0 && s.st_uid == geteuid() && s.st_mode == S_IFDIR | 0o700
    }

    init?(_ root: URL, _ base: Int32, _ id: String) {
      let fd = openat(base, id, Self.flags | O_EXLOCK)
      guard fd >= 0 else { return nil }
      guard Self.isPrivate(fd) else {
        close(fd)
        return nil
      }
      let parent = dup(base)
      guard parent >= 0 else {
        close(fd)
        return nil
      }
      _ = fcntl(parent, F_SETFD, FD_CLOEXEC)
      self.parent = parent
      self.id = id
      folder = fd
      url = root.appendingPathComponent(id, isDirectory: true)
    }

    // Never return a new path via a renamed or substituted live directory.
    var isCurrent: Bool {
      var expected = stat()
      var entry = stat()
      return fstat(parent, &expected) == 0
        && lstat(url.deletingLastPathComponent().path, &entry) == 0
        && expected.st_dev == entry.st_dev && expected.st_ino == entry.st_ino
        && fstat(folder, &expected) == 0
        && fstatat(parent, id, &entry, AT_SYMLINK_NOFOLLOW) == 0
        && expected.st_dev == entry.st_dev && expected.st_ino == entry.st_ino
    }

    deinit {
      var actual = stat()
      var named = stat()
      if fstat(folder, &actual) == 0,
        fstatat(parent, id, &named, AT_SYMLINK_NOFOLLOW) == 0,
        actual.st_ino == named.st_ino, actual.st_dev == named.st_dev
      {
        unlinkat(parent, id, AT_REMOVEDIR)
      }
      close(folder)
      close(parent)
    }

    static func eachName(in fd: Int32, _ body: (String) -> Void) {
      let copy = openat(fd, ".", flags)
      guard copy >= 0 else { return }
      guard let stream = fdopendir(copy) else {
        close(copy)
        return
      }
      defer { closedir(stream) }
      while let entry = readdir(stream) {
        let length = Int(entry.pointee.d_namlen)
        let name = withUnsafeBytes(of: &entry.pointee.d_name) {
          String(validating: $0.prefix(length), as: UTF8.self)
        }
        if let name, name != ".", name != ".." { body(name) }
      }
    }

    // Attach ownership to the private directory, not to the file the user exports.
    // A file swapped into a generated path must survive both deinit and crash recovery.
    private func stamp(_ info: stat) -> String {
      let birth = info.st_birthtimespec
      return "\(info.st_dev)-\(info.st_ino)-\(birth.tv_sec)-\(birth.tv_nsec)"
    }

    func write(_ data: Data, named name: String) throws {
      let fd = openat(folder, name, O_CREAT | O_WRONLY | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o400)
      guard fd >= 0 else { throw POSIXError(.EACCES) }
      let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      defer { try? file.close() }
      var info = stat()
      guard fstat(fd, &info) == 0 else { throw POSIXError(.EIO) }
      let token = stamp(info)
      guard
        fsetxattr(folder, "com.qiqiao.scratch." + name, token, token.utf8.count, 0, XATTR_CREATE)
          == 0
      else {
        var entry = stat()
        if fstatat(folder, name, &entry, AT_SYMLINK_NOFOLLOW) == 0, stamp(entry) == token {
          unlinkat(folder, name, 0)
        }
        throw POSIXError(.EIO)
      }
      do {
        try file.write(contentsOf: data)
        try file.close()
      } catch {
        discard(name)
        throw error
      }
    }

    func discard(_ name: String) {
      var info = stat()
      guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
        info.st_mode == S_IFREG | 0o400, info.st_uid == geteuid(), info.st_nlink == 1
      else { return }
      let key = "com.qiqiao.scratch." + name
      let token = Array(stamp(info).utf8)
      var bytes = [UInt8](repeating: 0, count: token.count)
      guard fgetxattr(folder, key, &bytes, token.count, 0, 0) == token.count,
        bytes == token, unlinkat(folder, name, 0) == 0
      else { return }
      fremovexattr(folder, key, 0)
    }
  }
}
