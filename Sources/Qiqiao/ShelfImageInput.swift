import CoreGraphics
import Darwin
import Foundation
import ImageIO

/// Capture a selected revision without keeping every image open while the user
/// arranges pages. A fresh descriptor belongs to just one ImageIO source.
struct ShelfImageInput: Sendable {
  let url: URL
  private let original: stat?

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

  func source() throws -> CGImageSource {
    try verify()
    let invalid = ShelfImages.Failure.input(url.lastPathComponent)
    let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw invalid }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, matches(info) else { throw ShelfImages.Failure.sourceChanged }
    guard info.st_size <= 128 * 1024 * 1024 else { throw ShelfImages.Failure.limit(url.lastPathComponent) }
    guard info.st_size > 0 else { throw invalid }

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
    guard let provider = CGDataProvider(directInfo: owner.toOpaque(), size: info.st_size, callbacks: &callbacks)
    else { owner.release(); throw invalid }
    guard let source = CGImageSourceCreateWithDataProvider(provider, nil) else { throw invalid }
    return source
  }
}
