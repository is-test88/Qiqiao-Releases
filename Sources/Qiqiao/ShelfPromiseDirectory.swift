import CryptoKit
import Darwin
import Foundation
import Synchronization

/// A single drag owns one locked directory. Only files verified on a receiver
/// callback are ours to delete. Never recursively remove an untrusted delivery.
final class ShelfPromiseDirectory: Sendable {
  let url: URL
  private let pool: Pool
  private let id: String
  private let fd: Int32
  private let closed = Mutex(false)
  private static let shared = Pool(in: FileManager.default.temporaryDirectory)
  private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
  private static let owner = "com.qiqiao.promise.directory"

  static func cleanExpired() { shared.cleanExpired() }
  static func cleanSession() { shared.cleanSession() }
  static func contains(_ url: URL) -> Bool { shared.contains(url) }

  convenience init() throws { try self.init(pool: Self.shared) }

  init(pool: Pool) throws {
    let parent = try pool.openRoot(create: true)
    defer { close(parent) }
    let id = UUID().uuidString
    guard mkdirat(parent, id, 0o700) == 0 else { throw POSIXError(.EACCES) }
    let folder = try Self.lock(parent, id, create: true)
    self.pool = pool
    self.id = id
    fd = folder
    url = pool.root.appendingPathComponent(id, isDirectory: true)
    pool.register(self)
  }

  deinit {
    pool.unregister(id)
    finish()
    close(fd)
  }

  private func finish() {
    closed.withLock { done in
      guard !done else { return }
      done = true
      guard let parent = try? pool.openRoot(create: false) else { return }
      defer { close(parent) }
      Self.clean(parent, id, fd)
    }
  }

  private static func alias(_ path: String) -> String {
    if path.hasPrefix("/private/var/") || path.hasPrefix("/private/tmp/") {
      return String(path.dropFirst("/private".count))
    }
    return path
  }

  private func directName(_ candidate: URL) -> String? {
    guard candidate.isFileURL, candidate.host?.isEmpty != false || candidate.host == "localhost",
      candidate.user == nil,
      candidate.password == nil, candidate.port == nil, candidate.query == nil,
      candidate.fragment == nil, !candidate.hasDirectoryPath, !candidate.path.utf8.contains(0)
    else { return nil }
    let name = candidate.lastPathComponent
    guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
    let parent = candidate.deletingLastPathComponent().path
    guard Self.alias(parent) == Self.alias(url.path),
      candidate.path == parent + "/" + name
    else { return nil }
    return name
  }

  // Never use a resolved path to admit a delivery. The provider may return a
  // sibling, an alias or a symlink even when it advertised a regular file.
  func check(_ candidate: URL) throws -> Int64 {
    try closed.withLock { done in
      guard !done, let name = directName(candidate) else { throw POSIXError(.EINVAL) }
      let parent = try pool.openRoot(create: false)
      defer { close(parent) }
      guard Self.current(parent, id, fd), let initial = Self.regular(fd, name) else {
        throw POSIXError(.EACCES)
      }
      let file = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
      guard file >= 0 else { throw POSIXError(.EACCES) }
      defer { close(file) }
      var actual = stat()
      guard fstat(file, &actual) == 0, Self.identity(initial) == Self.identity(actual),
        actual.st_nlink == 1, let entry = Self.regular(fd, name),
        Self.identity(entry) == Self.identity(actual), Self.current(parent, id, fd)
      else { throw POSIXError(.ESTALE) }
      let token = Self.identity(actual)
      let key = Self.key(name)
      guard Self.matches(fd, key, token) || Self.record(fd, key, token) else {
        throw POSIXError(.ESTALE)
      }
      guard actual.st_size >= 0, actual.st_size <= 512 * 1024 * 1024 else {
        Self.remove(fd, name)
        throw POSIXError(.EFBIG)
      }
      var finderInfo = [UInt8](repeating: 0, count: 32)
      if fgetxattr(file, "com.apple.FinderInfo", &finderInfo, 32, 0, 0) >= 10,
        finderInfo[8] & 0x80 != 0
      {
        Self.remove(fd, name)
        throw POSIXError(.EINVAL)
      }
      return actual.st_size
    }
  }

  func discard(_ candidate: URL) {
    closed.withLock { done in
      guard !done, let name = directName(candidate) else { return }
      Self.remove(fd, name)
    }
  }

  private static func identity(_ s: stat) -> String {
    let birth = s.st_birthtimespec
    return "\(s.st_dev)-\(s.st_ino)-\(birth.tv_sec)-\(birth.tv_nsec)"
  }

  private static func key(_ name: String) -> String {
    // A promised filename can exceed the extended attribute name limit.
    let bytes = Data(name.lowercased().precomposedStringWithCanonicalMapping.utf8)
    return "com.qiqiao.promise." + Data(SHA256.hash(data: bytes)).base64EncodedString()
  }

  private static func record(_ fd: Int32, _ key: String, _ token: String) -> Bool {
    fsetxattr(fd, key, token, token.utf8.count, 0, XATTR_CREATE) == 0
  }

  private static func matches(_ fd: Int32, _ key: String, _ token: String) -> Bool {
    let expected = Array(token.utf8)
    var bytes = [UInt8](repeating: 0, count: expected.count)
    return fgetxattr(fd, key, &bytes, expected.count, 0, 0) == expected.count && bytes == expected
  }

  private static func regular(_ folder: Int32, _ name: String) -> stat? {
    var info = stat()
    guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
      info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == geteuid(),
      info.st_flags & UInt32(SF_DATALESS) == 0
    else { return nil }
    return info
  }

  private static func remove(_ folder: Int32, _ name: String) {
    let attribute = key(name)
    guard let info = regular(folder, name), matches(folder, attribute, identity(info)),
      let last = regular(folder, name), identity(last) == identity(info),
      unlinkat(folder, name, 0) == 0
    else { return }
    fremovexattr(folder, attribute, 0)
  }

  private static func privateFolder(_ fd: Int32) -> stat? {
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode == S_IFDIR | 0o700, info.st_uid == geteuid()
    else { return nil }
    return info
  }

  private static func current(_ parent: Int32, _ id: String, _ fd: Int32) -> Bool {
    var named = stat()
    guard let held = privateFolder(fd),
      fstatat(parent, id, &named, AT_SYMLINK_NOFOLLOW) == 0, identity(named) == identity(held)
    else { return false }
    return matches(fd, owner, id + identity(held))
  }

  private static func lock(_ parent: Int32, _ id: String, create: Bool) throws -> Int32 {
    let fd = openat(parent, id, directoryFlags | O_EXLOCK)
    guard fd >= 0 else { throw POSIXError(.EAGAIN) }
    guard let info = privateFolder(fd), !create || record(fd, owner, id + identity(info)),
      current(parent, id, fd)
    else {
      close(fd)
      throw POSIXError(.EACCES)
    }
    return fd
  }

  private static func clean(_ parent: Int32, _ id: String, _ folder: Int32) {
    guard current(parent, id, folder) else { return }
    eachName(in: folder) { remove(folder, $0) }
    if current(parent, id, folder) { unlinkat(parent, id, AT_REMOVEDIR) }
  }

  private static func eachName(in fd: Int32, _ body: (String) -> Void) {
    let copy = openat(fd, ".", directoryFlags)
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

  final class Pool: Sendable {
    private struct Weak: Sendable { weak var directory: ShelfPromiseDirectory? }
    private let active = Mutex([String: Weak]())
    fileprivate let root: URL

    init(in directory: URL) {
      root = directory.appendingPathComponent("Qiqiao-Promises-v1", isDirectory: true)
    }

    fileprivate func openRoot(create: Bool) throws -> Int32 {
      if create, mkdir(root.path, 0o700) != 0, errno != EEXIST { throw POSIXError(.EACCES) }
      let base = open(root.path, directoryFlags)
      guard base >= 0 else { throw POSIXError(.EACCES) }
      guard privateFolder(base) != nil else {
        close(base)
        throw POSIXError(.EACCES)
      }
      return base
    }

    fileprivate func register(_ directory: ShelfPromiseDirectory) {
      active.withLock { $0[directory.id] = Weak(directory: directory) }
    }

    fileprivate func unregister(_ id: String) { active.withLock { $0[id] = nil } }

    func cleanSession() {
      let leases = active.withLock { $0.values.compactMap(\.directory) }
      for lease in leases { lease.finish() }
    }

    func cleanExpired() {
      guard let base = try? openRoot(create: false) else { return }
      defer { close(base) }
      eachName(in: base) { id in
        guard UUID(uuidString: id)?.uuidString == id, let fd = try? lock(base, id, create: false)
        else { return }
        defer { close(fd) }
        clean(base, id, fd)
      }
    }

    func contains(_ url: URL) -> Bool {
      // Called when snapshotting on the main actor. Do not stat files, resolve
      // symlinks or contact network mounts here.
      guard url.isFileURL, url.host?.isEmpty != false || url.host == "localhost",
        !url.path.utf8.contains(0)
      else { return false }
      let path = alias(root.path.lowercased())
      var parts: [Substring] = []
      for part in url.path.split(separator: "/") where part != "." {
        if part == ".." { _ = parts.popLast() } else { parts.append(part) }
      }
      let candidate = alias("/" + parts.joined(separator: "/").lowercased())
      return candidate == path || candidate.hasPrefix(path + "/")
    }
  }
}

extension ShelfPromiseDirectory {
  func writeIntentCopy(name: String, data: Data) throws -> URL {
    guard !name.isEmpty, !name.hasPrefix("."), name.utf8.count <= 255,
      !name.contains("/"), !name.contains(":"), !name.contains("\\"),
      name.rangeOfCharacter(from: .controlCharacters) == nil
    else { throw POSIXError(.EINVAL) }
    let file = url.appendingPathComponent(name, isDirectory: false)
    let descriptor = openat(fd, name, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw POSIXError(.EIO) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    // Register the empty inode before writing so a failed copy is still cleaned up.
    guard try check(file) == 0 else { throw POSIXError(.EIO) }
    try Task.checkCancellation()
    try handle.write(contentsOf: data)
    try handle.close()
    guard try check(file) == Int64(data.count) else { throw POSIXError(.EIO) }
    return file.standardizedFileURL
  }
}
