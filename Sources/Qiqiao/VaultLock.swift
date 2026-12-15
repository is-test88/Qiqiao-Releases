import Darwin
import Foundation

// Keep the lock outside SQLite so it also serializes the first creation and
// removal. The empty lock file must not be unlinked while other apps may open it.
struct VaultRevision: Equatable, Sendable {
  let device: dev_t
  let inode: ino_t
  let size: off_t
  let seconds: time_t
  let nanoseconds: Int
  static func read(_ file: URL) throws -> Self? {
    var info = stat()
    guard lstat(file.path, &info) == 0 else {
      if errno == ENOENT { return nil }
      throw StoreError.write
    }
    guard (info.st_mode & S_IFMT) == S_IFREG else { throw StoreError.damaged }
    return Self(
      device: info.st_dev, inode: info.st_ino, size: info.st_size,
      seconds: info.st_ctimespec.tv_sec, nanoseconds: info.st_ctimespec.tv_nsec)
  }
  static func synchronized<T>(_ file: URL, _ body: () throws -> T) throws -> T {
    let lock = file.appendingPathExtension("lock")
    let fd = open(
      lock.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK, 0o600)
    guard fd >= 0 else { throw StoreError.write }
    defer { close(fd) }
    return try body()
  }
}
