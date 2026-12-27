import CoreGraphics
import Darwin
import Foundation
import ImageIO

/// Capture a selected revision without keeping every image open while the user
/// arranges pages. A fresh descriptor belongs to just one ImageIO source.
struct ShelfImageInput: Sendable, Equatable {
  let url: URL
  private let original: stat?

  // A publication receipt must describe the descriptor just checked, even
  // when the receiver replaces the named file before the UI resumes.
  init(verified url: URL, revision: stat) {
    self.url = url
    original = revision
  }

  init(_ url: URL) {
    self.url = url
    var info = stat()
    if url.isFileURL, ["", "localhost"].contains(url.host ?? ""), !url.path.utf8.contains(0),
      lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG {
      original = info
    } else {
      original = nil
    }
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.url == rhs.url else { return false }
    guard let revision = rhs.original else { return lhs.original == nil }
    return lhs.matches(revision)
  }

  private func matches(_ item: stat) -> Bool {
    guard let original else { return false }
    return item.st_mode & S_IFMT == S_IFREG && item.st_dev == original.st_dev
      && item.st_ino == original.st_ino && item.st_size == original.st_size
      && item.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec
      && item.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec
      && item.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec
      && item.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec
  }

  func verify() throws {
    try Task.checkCancellation()
    guard original != nil else { throw ShelfImages.Failure.input(url.lastPathComponent) }
    var info = stat()
    guard lstat(url.path, &info) == 0, matches(info) else { throw ShelfImages.Failure.sourceChanged }
  }

  var byteCount: Int? { original.map { Int($0.st_size) } }

  private func openRevision(maximumBytes: Int) throws -> (FileHandle, Int) {
    try verify()
    let invalid = ShelfImages.Failure.input(url.lastPathComponent)
    let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw invalid }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, matches(info) else { throw ShelfImages.Failure.sourceChanged }
    guard info.st_size <= maximumBytes else { throw ShelfImages.Failure.limit(url.lastPathComponent) }
    guard info.st_size > 0 else { throw invalid }
    return (file, Int(info.st_size))
  }

  /// Bind every sequential pass to the selected revision, including PDF's
  /// separate color and soft-mask passes. Never map a mutable external file.
  func withReader<T>(maximumBytes: Int = 128 * 1024 * 1024, _ body: (FileHandle, Int) throws -> T) throws -> T {
    let (file, length) = try openRevision(maximumBytes: maximumBytes)
    defer { try? file.close() }
    let result = try body(file, length)
    var final = stat()
    guard fstat(file.fileDescriptor, &final) == 0, matches(final) else { throw ShelfImages.Failure.sourceChanged }
    try verify()
    return result
  }

  /// An immutable snapshot of an already flattened screenshot. Recheck both
  /// the descriptor and its name, including changes concurrent with reading.
  func verifiedData(maximumBytes: Int) throws -> Data {
    let (file, length) = try openRevision(maximumBytes: maximumBytes)
    let bytes: Data? = length >= LargeImageBuffer.threshold
      ? try LargeImageBuffer.read(file, length: length) : try file.read(upToCount: length)
    var final = stat()
    guard let bytes, bytes.count == length,
      fstat(file.fileDescriptor, &final) == 0, matches(final)
    else { throw ShelfImages.Failure.sourceChanged }
    try verify()
    return bytes
  }

  /// Bind the captured revision to the image we actually rendered. Checking
  /// the identity alone would accept a replacement made before the first stat.
  /// Bound the read buffer for long screenshots already resident in memory.
  func verifyContents(of png: Data) throws {
    let (file, length) = try openRevision(maximumBytes: png.count)
    guard length == png.count else { throw ShelfImages.Failure.sourceChanged }
    try png.withUnsafeBytes { data in
      try Self.readBlocks(file, length: length) { chunk, offset in
        guard memcmp(data.baseAddress! + offset, chunk.baseAddress!, chunk.count) == 0
        else { throw ShelfImages.Failure.sourceChanged }
      }
    }
    var final = stat()
    guard fstat(file.fileDescriptor, &final) == 0, matches(final) else { throw ShelfImages.Failure.sourceChanged }
    try verify()
  }

  // FileHandle.read can leave a separate autoreleased allocation for
  // every chunk on a worker queue. Reuse one buffer for the entire pass.
  static func readBlocks(_ file: FileHandle, length: Int, cancellable: Bool = true,
                         _ use: (UnsafeRawBufferPointer, Int) throws -> Void) throws {
    guard length > 0 else { return }
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: min(length, 256 * 1024), alignment: 16)
    defer { buffer.deallocate() }
    var offset = 0
    while offset < length {
      if cancellable { try Task.checkCancellation() }
      let n = pread(file.fileDescriptor, buffer.baseAddress!, min(length - offset, buffer.count), off_t(offset))
      if n < 0 && errno == EINTR { continue }
      guard n > 0 else { throw ShelfImages.Failure.sourceChanged }
      try use(UnsafeRawBufferPointer(rebasing: buffer.prefix(n)), offset)
      offset += n
    }
  }

  func source() throws -> CGImageSource {
    let (file, length) = try openRevision(maximumBytes: 128 * 1024 * 1024)
    let invalid = ShelfImages.Failure.input(url.lastPathComponent)

    // ImageIO may read lazily. Bind it to the checked file, never reopen the
    // pathname or map mutable storage into memory. Only read the requested bytes.
    var callbacks = CGDataProviderDirectCallbacks(
      version: 0, getBytePointer: nil, releaseBytePointer: nil,
      getBytesAtPosition: { pointer, buffer, offset, count in
        guard let pointer, offset >= 0 else { return 0 }
        let handle = Unmanaged<FileHandle>.fromOpaque(pointer).takeUnretainedValue()
        var done = 0
        while done < count {
          let n = pread(handle.fileDescriptor, buffer.advanced(by: done), count - done, offset + Int64(done))
          if n < 0 && errno == EINTR { continue }
          guard n > 0 else { break }
          done += n
        }
        return done
      },
      releaseInfo: { pointer in
        if let pointer { Unmanaged<FileHandle>.fromOpaque(pointer).release() }
      })
    let owner = Unmanaged.passRetained(file)
    guard let provider = CGDataProvider(directInfo: owner.toOpaque(), size: off_t(length), callbacks: &callbacks)
    else { owner.release(); throw invalid }
    guard let source = CGImageSourceCreateWithDataProvider(provider, nil) else { throw invalid }
    return source
  }
}
