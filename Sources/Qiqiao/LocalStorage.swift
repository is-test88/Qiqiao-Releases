import CryptoKit
import Darwin
import Foundation

// Keep local files private to the current account. The key and archive share
// the same protection boundary. Copying the entire directory copies both.
struct LocalStorage {
  let directory: URL

  // TMPDIR can point at a remote volume. Check the actual open object
  // before writing even the first byte. Never log or retain volume data.
  static func hasSpace(on descriptor: Int32, for bytes: Int, localOnly: Bool = false) -> Bool? {
    var volume = statfs()
    guard bytes >= 0, fstatfs(descriptor, &volume) == 0, volume.f_bsize > 0 else { return nil }
    if localOnly && volume.f_flags & UInt32(MNT_LOCAL) == 0 { return false }
    let block = UInt64(volume.f_bsize)
    return (UInt64(bytes) + block - 1) / block <= volume.f_bavail
  }

  func read(_ name: String, limit: Int) throws -> Data? {
    let fd = open(directory.appendingPathComponent(name).path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else {
      if errno == ENOENT { return nil }
      throw StoreError.key
    }
    let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? input.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_uid == geteuid(), info.st_mode & 0o077 == 0, info.st_nlink == 1,
      info.st_size > 0, info.st_size <= limit,
      let bytes = try input.read(upToCount: limit + 1), bytes.count == info.st_size
    else { throw StoreError.key }
    return bytes
  }

  func write(_ data: Data, name: String, replace: Bool) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let temp = directory.appendingPathComponent("." + UUID().uuidString)
    let path = directory.appendingPathComponent(name).path
    let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw StoreError.write }
    let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? output.close(); unlink(temp.path) }
    try output.write(contentsOf: data)
    try output.synchronize()
    try output.close()
    guard renamex_np(temp.path, path, replace ? 0 : UInt32(RENAME_EXCL)) == 0 else {
      if !replace && errno == EEXIST { return }
      throw StoreError.write
    }
  }

  func key(_ account: String, create: Bool) throws -> SymmetricKey {
    let name = account + ".local-key.v1"
    if let data = try read(name, limit: 32) {
      guard data.count == 32 else { throw StoreError.key }
      return SymmetricKey(data: data)
    }
    guard create else { throw StoreError.key }
    let key = SymmetricKey(size: .bits256)
    try write(key.withUnsafeBytes { Data($0) }, name: name, replace: false)
    // Another process may have published its key first.
    return try self.key(account, create: false)
  }
}
