import CryptoKit
import Darwin
import Foundation

actor BarArchiveStore {
  private static let name = "bar-profiles.v1"
  private static let aad = Data(name.utf8)
  private static let overhead = 12 + 16  // AES.GCM combined nonce and tag
  private let directory: URL
  private let file: URL
  private let testKey: SymmetricKey?

  private struct Stamp: Equatable {
    let revision: VaultRevision
    // Oversized files are never read into memory. Only explicit removal is permitted.
    let digest: SHA256.Digest?
  }
  private enum State {
    case unread, empty
    case loaded(Stamp)
    case damaged(Stamp)
  }
  private var state = State.unread

  init(directory: URL, testKey: SymmetricKey? = nil) {
    self.directory = directory
    file = directory.appendingPathComponent(Self.name)
    self.testKey = testKey
  }

  // Match the VaultRevision lock protocol, but surface contention separately from
  // I/O failures so the UI pauses automatic writes until an explicit reload.
  private func locked<T>(_ body: () throws -> T) throws -> T {
    let lock = file.appendingPathExtension("lock")
    let fd = open(
      lock.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK, 0o600)
    guard fd >= 0 else { throw errno == EWOULDBLOCK ? StoreError.changed : StoreError.write }
    defer { close(fd) }
    return try body()
  }

  // A directory, symlink or unreadable path is not a deletable damaged archive.
  private func revision() throws -> VaultRevision? {
    do { return try VaultRevision.read(file) } catch { throw StoreError.write }
  }

  private func snapshot() throws -> (stamp: Stamp, bytes: Data?)? {
    guard let before = try revision() else { return nil }
    guard before.size <= BarProfiles.archiveLimit + Self.overhead else {
      return (Stamp(revision: before, digest: nil), nil)
    }
    let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw StoreError.write }
    let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? input.close() }
    let bytes = try input.read(upToCount: Int(before.size) + 1) ?? Data()
    guard try revision() == before else { throw StoreError.changed }
    guard bytes.count == before.size else { throw StoreError.write }
    return (Stamp(revision: before, digest: SHA256.hash(data: bytes)), bytes)
  }

  func load() throws -> Data? {
    state = .unread
    guard try revision() != nil else {
      state = .empty
      return nil
    }
    return try locked {
      guard let current = try snapshot() else {
        state = .empty
        return nil
      }
      guard let bytes = current.bytes, bytes.count >= Self.overhead else {
        state = .damaged(current.stamp)
        throw StoreError.damaged
      }
      let key = try testKey ?? LocalStorage(directory: directory).key("bar", create: false)
      let plaintext: Data
      do {
        let box = try AES.GCM.SealedBox(combined: bytes)
        plaintext = try AES.GCM.open(box, using: key, authenticating: Self.aad)
      } catch CryptoKitError.authenticationFailure {
        state = .damaged(current.stamp)
        throw StoreError.damaged
      }
      state = .loaded(current.stamp)
      return plaintext
    }
  }

  func save(_ data: Data) throws {
    let expected: Stamp?
    switch state {
    case .unread, .damaged: throw StoreError.changed
    case .empty: expected = nil
    case .loaded(let stamp): expected = stamp
    }
    guard data.count <= BarProfiles.archiveLimit else { throw StoreError.write }
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try locked {
      guard try snapshot()?.stamp == expected else { throw StoreError.changed }
      let key = try testKey ?? LocalStorage(directory: directory).key("bar", create: expected == nil)
      guard let bytes = try AES.GCM.seal(data, using: key, authenticating: Self.aad).combined
      else { throw StoreError.write }
      let temp = directory.appendingPathComponent("." + UUID().uuidString)
      let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
      guard fd >= 0 else { throw StoreError.write }
      let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      defer {
        try? output.close()
        unlink(temp.path)
      }
      try output.write(contentsOf: bytes)
      try output.synchronize()
      try output.close()
      guard try revision() == expected?.revision else { throw StoreError.changed }
      guard rename(temp.path, file.path) == 0 else { throw StoreError.write }
      state = .unread
      guard let written = try snapshot(), written.bytes == bytes else { throw StoreError.changed }
      state = .loaded(written.stamp)
    }
  }

  // Only the caller's explicit, confirmed clear action may discard a corrupt file.
  func erase() throws {
    let expected: Stamp
    switch state {
    case .unread: throw StoreError.changed
    case .empty:
      guard try revision() == nil else { throw StoreError.changed }
      return
    case .loaded(let stamp), .damaged(let stamp): expected = stamp
    }
    try locked {
      guard try snapshot()?.stamp == expected else { throw StoreError.changed }
      guard unlink(file.path) == 0 else { throw StoreError.write }
      state = .empty
    }
  }
}
