import CryptoKit
import Darwin
import Foundation
import Synchronization

final class ClipMCPChannel: Sendable {
  enum Failure: String, LocalizedError {
    case directory = "本机通信目录不可用，请检查七巧的临时目录"
    case busy = "本机通信入口已被占用，请先关闭旧会话"
    case connection = "本机通信未连接，请先在七巧中授权"
    case peer = "无法确认通信双方来自同一份七巧"
    case closed = "本次本机通信已结束"
    var errorDescription: String? { rawValue }
  }

  private struct Location: Sendable {
    let path: String
    let name: String
    let directory: Int32
    var lockName: String { name + ".lock" }

    init(_ url: URL) throws {
      // Darwin sockaddr_un has only 104 bytes for the entire path. A long
      // caller directory still gets a separate name in the app's private temp.
      let (original, raw) = try Self.openFolder(url)
      let short = ".qqclip.sock"
      if raw.utf8.count + 1 + short.utf8.count < 104 {
        directory = original
        path = raw
        name = short
      } else {
        Darwin.close(original)
        let (tmp, base) = try Self.openFolder(FileManager.default.temporaryDirectory)
        let key = SHA256.hash(data: Data(raw.utf8)).prefix(12)
          .map { String(format: "%02x", $0) }.joined()
        guard base.utf8.count + 1 + key.utf8.count + 1 < 104 else {
          Darwin.close(tmp)
          throw Failure.directory
        }
        directory = tmp
        path = base
        name = "." + key
      }
    }

    private static func openFolder(_ url: URL) throws -> (Int32, String) {
      let encoded = url.path(percentEncoded: true)
      guard url.isFileURL, url.baseURL == nil, url.host?.isEmpty != false,
        url.user == nil, url.password == nil, url.port == nil, url.fragment == nil, url.query == nil,
        !encoded.lowercased().contains("%2f"), let raw = encoded.removingPercentEncoding,
        raw.hasPrefix("/"), !raw.hasPrefix("//"), !raw.utf8.contains(0),
        !raw.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
      else { throw Failure.directory }
      var path = raw.hasPrefix("/var/") || raw.hasPrefix("/tmp/") ? "/private" + raw : raw
      while path.hasSuffix("/") { path.removeLast() }
      let fd = open(path, O_DIRECTORY | O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
      guard fd >= 0 else { throw Failure.directory }
      var info = stat()
      guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else {
        Darwin.close(fd)
        throw Failure.directory
      }
      return (fd, path)
    }

    func socketInfo() throws -> stat? {
      var info = stat()
      guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
        if errno == ENOENT { return nil }
        throw Failure.connection
      }
      guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid(), info.st_nlink == 1
      else { throw Failure.busy }
      return info
    }

    func remove(_ entry: String, matching expected: stat) {
      var current = stat()
      if fstatat(directory, entry, &current, AT_SYMLINK_NOFOLLOW) == 0,
        current.st_dev == expected.st_dev, current.st_ino == expected.st_ino {
        unlinkat(directory, entry, 0)
      }
    }

    func withAddress(_ call: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws {
      let (current, _) = try Self.openFolder(URL(fileURLWithPath: path, isDirectory: true))
      defer { Darwin.close(current) }
      var a = stat(), b = stat()
      guard fstat(current, &a) == 0, fstat(directory, &b) == 0,
        a.st_dev == b.st_dev, a.st_ino == b.st_ino else { throw Failure.directory }
      var address = sockaddr_un()
      let bytes = Array((path + "/" + name).utf8) + [UInt8(0)]
      guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.directory }
      address.sun_family = sa_family_t(AF_UNIX)
      address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
      withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
      let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          call($0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      guard result == 0 else { throw Failure.connection }
    }
  }

  private struct Listener: Sendable {
    let location: Location
    let lock: Int32
    let lockInfo: stat
    let fd: Int32
    let socketInfo: stat
    let wake: [Int32]

    func stop() {
      // Every blocked accept owns a duplicate read end. Closing the only
      // writer wakes every poll without racing a reused descriptor number.
      Darwin.close(wake[1])
      Darwin.close(wake[0])
      Darwin.close(fd)
      location.remove(location.name, matching: socketInfo)
      location.remove(location.lockName, matching: lockInfo)
      Darwin.close(lock)
      Darwin.close(location.directory)
    }
  }

  private let state: Mutex<Listener?>

  init(directory: URL) throws {
    let location = try Location(directory)
    var installed = false
    defer { if !installed { Darwin.close(location.directory) } }
    let lock = openat(location.directory, location.lockName,
      O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW_ANY | O_EXLOCK | O_NONBLOCK, 0o600)
    guard lock >= 0 else { throw Failure.busy }
    defer { if !installed { Darwin.close(lock) } }
    var lockInfo = stat()
    guard fstat(lock, &lockInfo) == 0, lockInfo.st_mode & S_IFMT == S_IFREG,
      lockInfo.st_uid == geteuid(), lockInfo.st_nlink == 1, lockInfo.st_size == 0,
      lockInfo.st_mode & 0o077 == 0 else { throw Failure.busy }
    defer { if !installed { location.remove(location.lockName, matching: lockInfo) } }
    if let stale = try location.socketInfo() { location.remove(location.name, matching: stale) }
    let listener = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard listener >= 0 else { throw Failure.connection }
    defer { if !installed { Darwin.close(listener) } }
    guard fcntl(listener, F_SETFD, FD_CLOEXEC) == 0,
      fcntl(listener, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.connection }
    try location.withAddress { Darwin.bind(listener, $0, $1) }
    guard let info = try location.socketInfo() else { throw Failure.connection }
    defer { if !installed { location.remove(location.name, matching: info) } }
    guard fchmodat(location.directory, location.name, 0o600, AT_SYMLINK_NOFOLLOW) == 0,
      listen(listener, 4) == 0 else { throw Failure.connection }
    var wake: [Int32] = [-1, -1]
    guard pipe(&wake) == 0 else { throw Failure.connection }
    defer { if !installed { for fd in wake { Darwin.close(fd) } } }
    guard wake.allSatisfy({ fcntl($0, F_SETFD, FD_CLOEXEC) == 0 }) else { throw Failure.connection }
    state = Mutex(Listener(location: location, lock: lock, lockInfo: lockInfo, fd: listener,
      socketInfo: info, wake: wake))
    installed = true
  }

  deinit { close() }

  func close() {
    state.withLock {
      $0?.stop()
      $0 = nil
    }
  }

  func acceptPeer() throws -> Int32 {
    let wake = try state.withLock { current in
      guard let current else { throw Failure.closed }
      let copy = fcntl(current.wake[0], F_DUPFD_CLOEXEC, 0)
      guard copy >= 0 else { throw Failure.connection }
      return copy
    }
    defer { Darwin.close(wake) }
    let listener = try state.withLock { current in
      guard let current else { throw Failure.closed }
      let copy = fcntl(current.fd, F_DUPFD_CLOEXEC, 0)
      guard copy >= 0 else { throw Failure.connection }
      return copy
    }
    defer { Darwin.close(listener) }
    let readable = Int16(POLLIN)
    var fds = [pollfd(fd: listener, events: readable, revents: 0),
               pollfd(fd: wake, events: readable, revents: 0)]
    while true {
      let ready = poll(&fds, 2, -1)
      if ready < 0 && errno == EINTR { continue }
      guard ready > 0, fds[1].revents == 0 else { throw Failure.closed }
      guard fds[0].revents & readable != 0 else { throw Failure.connection }
      let peer = Darwin.accept(listener, nil, nil)
      if peer < 0 && (errno == EAGAIN || errno == EINTR) { continue }
      guard peer >= 0 else { throw Failure.connection }
      do {
        try Self.validate(peer)
        guard state.withLock({ $0 != nil }) else { throw Failure.closed }
        return peer
      } catch {
        Darwin.close(peer)
        throw error
      }
    }
  }

  static func connect(directory: URL) throws -> Int32 {
    let location = try Location(directory)
    defer { Darwin.close(location.directory) }
    guard let before = try location.socketInfo(), before.st_mode & 0o077 == 0 else {
      throw Failure.connection
    }
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw Failure.connection }
    do {
      // Local connect needs no network handshake. Never wait behind a full
      // backlog. validate restores blocking I/O for the actual conversation.
      guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0
      else { throw Failure.connection }
      try location.withAddress { Darwin.connect(fd, $0, $1) }
      // The single-use server unlinks the listener immediately after accept.
      // Authenticate the connected endpoint, never a later owner of its path.
      try validate(fd)
      return fd
    } catch {
      Darwin.close(fd)
      throw error
    }
  }

  private static func validate(_ fd: Int32) throws {
    var one: Int32 = 1
    guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, 0) == 0,
      setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout.size(ofValue: one))) == 0
    else { throw Failure.connection }
    var uid = uid_t(), gid = gid_t(), pid = pid_t(), token = audit_token_t()
    var pidSize = socklen_t(MemoryLayout<pid_t>.size)
    var tokenSize = socklen_t(MemoryLayout<audit_token_t>.size)
    guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid(),
      getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &pidSize) == 0,
      pidSize == MemoryLayout<pid_t>.size, pid > 0,
      getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &tokenSize) == 0,
      tokenSize == MemoryLayout<audit_token_t>.size else { throw Failure.peer }
    // Resolve the authenticated audit token, not a path claimed by the relay.
    // Its process generation also rejects PID reuse after the connection.
    var mine = [CChar](repeating: 0, count: 4096)
    var theirs = mine
    let count = proc_pidpath(getpid(), &mine, 4096)
    guard count > 0, proc_pidpath_audittoken(&token, &theirs, 4096) == count,
      mine == theirs else { throw Failure.peer }
  }
}
