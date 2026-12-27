import CryptoKit
import Darwin
import Foundation

/// Record what the encoder actually wrote, not what happens to be at
/// the destination when an async progress callback returns. Recheck the
/// same open descriptor in bounded reads before sealing its revision.
final class ImageWriteStream {
  let handle: FileHandle
  private var digest = SHA256()
  private(set) var count: UInt64 = 0
  private(set) var failed = false
  private let limit: UInt64

  init(_ handle: FileHandle, limit: UInt64 = .max) {
    self.handle = handle
    self.limit = limit
  }

  // For file-backed content and completed, flattened output only.
  // Never stage an editable or unredacted source frame. The temporary inode has no
  // visible name, never maps a mutable source, and dies with the last Data.
  // A sandbox without anonymous scratch space can use its normal path.
  static func mappedData(limit: Int, _ body: (ImageWriteStream) throws -> Void) throws -> Data? {
    try withScratch(limit: limit, body) { descriptor, size in
      try mappedData(descriptor, size: size)
    }
  }

  static func mappedData(_ descriptor: Int32, size: Int) throws -> Data {
    guard size > 0, let base = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_PRIVATE, descriptor, 0),
      base != MAP_FAILED else { throw CocoaError(.fileReadUnknown) }
    return Data(bytesNoCopy: base, count: size, deallocator: .unmap)
  }

  static func withScratch<T>(limit: Int, _ body: (ImageWriteStream) throws -> Void,
                             use: (Int32, Int) throws -> T) throws -> T? {
    try Task.checkCancellation()
    guard limit > 0 else { throw CocoaError(.fileWriteUnknown) }
    return try withAnonymousFile { file in
      let stream = ImageWriteStream(file, limit: UInt64(limit))
      try body(stream)
      let size = Int(try stream.verify(file, anonymous: true).st_size)
      return try use(file.fileDescriptor, size)
    }
  }

  static func withAnonymousFile<T>(_ body: (FileHandle) throws -> T) throws -> T? {
    try Task.checkCancellation()
    guard let scratch = tmpfile() else { return nil }
    defer { fclose(scratch) }
    let descriptor = fileno(scratch)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_nlink == 0, info.st_mode & S_IFMT == S_IFREG,
      LocalStorage.hasSpace(on: descriptor, for: 1, localOnly: true) == true,
      fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 else { return nil }
    return try body(FileHandle(fileDescriptor: descriptor, closeOnDealloc: false))
  }

  // Only storage failures are recoverable by re-rendering in memory.
  // Do not swallow a cancelled draw, an invalid input or a copy limit.
  private enum ScratchError: Error { case unavailable }

  static func optionalScratch(budget: UInt64, reserving bytes: Int = 0,
                              _ body: (ImageWriteStream) throws -> Data) throws -> Data? {
    try Task.checkCancellation()
    guard budget > 0 else { return nil }
    do {
      return try withAnonymousFile { file in
        if bytes > 0, LocalStorage.hasSpace(on: file.fileDescriptor, for: bytes, localOnly: true) != true {
          throw ScratchError.unavailable
        }
        return try body(ImageWriteStream(file, limit: budget))
      }
    } catch ScratchError.unavailable {
      try Task.checkCancellation()
      return nil
    }
  }

  func appendToScratch(_ data: Data) throws {
    try data.withUnsafeBytes(appendToScratch)
  }

  func appendToScratch(_ bytes: UnsafeRawBufferPointer) throws {
    try Task.checkCancellation()
    guard put(bytes) == bytes.count, !failed else { throw ScratchError.unavailable }
  }

  func mappedSnapshot(allowingSave: Bool) throws -> Data {
    do {
      let size = Int(try verify(handle, anonymous: true).st_size)
      // A pending save keeps the encoded PNG alive. Release the scratch
      // file and retry in memory if only one copy fits on this volume.
      if allowingSave, LocalStorage.hasSpace(on: handle.fileDescriptor, for: size, localOnly: true) != true {
        throw ScratchError.unavailable
      }
      return try Self.mappedData(handle.fileDescriptor, size: size)
    } catch {
      try Task.checkCancellation()
      throw ScratchError.unavailable
    }
  }

  func write(contentsOf data: Data) throws {
    try Task.checkCancellation()
    guard data.withUnsafeBytes({ put($0) }) == data.count, !failed else { throw CocoaError(.fileWriteUnknown) }
  }

  func put(_ bytes: UnsafeRawBufferPointer) -> Int {
    guard !failed, let base = bytes.baseAddress else { return 0 }
    guard UInt64(bytes.count) <= limit - count else { failed = true; return 0 }
    var offset = 0
    while offset < bytes.count {
      let written = Darwin.write(handle.fileDescriptor, base + offset, bytes.count - offset)
      if written < 0 && errno == EINTR { continue }
      if written <= 0 { failed = true; return offset }
      offset += written
    }
    digest.update(bufferPointer: bytes)
    count += UInt64(bytes.count)
    return offset
  }

  // File promises use the already flattened capture only. No extra full
  // bitmap is kept while the receiver is writing or checking the result.
  func copyCapture(_ input: ShelfImageInput) throws {
    try input.withReader(maximumBytes: 512 * 1024 * 1024) { file, length in
      let signature: [UInt8] = [0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10]
      guard length >= signature.count else { throw ShelfImages.Failure.input(input.url.lastPathComponent) }
      try ShelfImageInput.readBlocks(file, length: length) { data, offset in
        if offset < signature.count, !data.prefix(signature.count - offset)
          .elementsEqual(signature.dropFirst(offset).prefix(data.count)) {
          throw ShelfImages.Failure.input(input.url.lastPathComponent)
        }
        guard put(data) == data.count else { throw CocoaError(.fileWriteUnknown) }
      }
    }
  }

  func verify(_ file: FileHandle, cancellable: Bool = true, anonymous: Bool = false) throws -> stat {
    if cancellable { try Task.checkCancellation() }
    guard !failed else { throw CocoaError(.fileWriteUnknown) }
    var sealed = stat()
    let fd = file.fileDescriptor
    guard fstat(fd, &sealed) == 0, sealed.st_size == count,
      sealed.st_mode & S_IFMT == S_IFREG, sealed.st_nlink == (anonymous ? 0 : 1) else { throw ShelfImages.Failure.changed }
    try Seal(revision: sealed, digest: digest.finalize()).checkBytes(file, cancellable: cancellable)
    return sealed
  }

  /// A successful rename changes ctime. Compare the bytes recorded by the
  /// encoder again before acknowledging the new name or releasing an old file.
  struct Seal {
    let revision: stat
    fileprivate let digest: SHA256.Digest

    fileprivate func checkBytes(_ file: FileHandle, cancellable: Bool) throws {
      var actual = SHA256()
      try ShelfImageInput.readBlocks(file, length: Int(revision.st_size), cancellable: cancellable) { bytes, _ in
        actual.update(bufferPointer: bytes)
      }
      guard actual.finalize() == digest else { throw ShelfImages.Failure.changed }
    }

    @discardableResult
    func verifyPublished(in directory: Int32, name: String, held: FileHandle? = nil) throws -> stat {
      let file: FileHandle
      if let held { file = held }
      else {
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw ShelfImages.Failure.changed }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      }
      defer { if held == nil { try? file.close() } }
      var initial = stat(), named = stat()
      guard fstat(file.fileDescriptor, &initial) == 0,
        ShelfRelocation.matches(revision, initial, moved: true) else { throw ShelfImages.Failure.changed }
      // A late cancellation must not turn a verified file into a duplicate retry.
      try checkBytes(file, cancellable: false)
      guard fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
        ShelfRelocation.matches(initial, named) else { throw ShelfImages.Failure.changed }
      return initial
    }
  }

  func seal() throws -> Seal {
    try Task.checkCancellation()
    try handle.synchronize()
    let revision = try verify(handle)
    var current = stat()
    guard fstat(handle.fileDescriptor, &current) == 0,
      ShelfRelocation.matches(revision, current) else { throw ShelfImages.Failure.changed }
    return Seal(revision: revision, digest: digest.finalize())
  }
}
