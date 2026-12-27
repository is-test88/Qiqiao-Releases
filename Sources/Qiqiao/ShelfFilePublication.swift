import Darwin
import Foundation

/// Foundation can recursively copy folders and packages, but its URL-based
/// writer must never follow a replacement of the user's chosen destination.
/// Prepare one item at a time in a private folder on the same volume. Only
/// the exclusive rename below is allowed to add an entry to the destination.
final class ShelfFilePublication {
  private let destination: ShelfImageDestination
  private let stage: ShelfImageDestination
  private var active: URL?
  private var captureStream: ImageWriteStream?
  private(set) var completed = 0

  init(in destination: ShelfImageDestination) throws {
    guard destination.isCurrent else { throw ShelfRelocation.Failure.changed }
    self.destination = destination
    let url = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                          appropriateFor: destination.root, create: true)
    do {
      stage = try ShelfImageDestination(url)
    } catch {
      rmdir(url.path)
      throw error
    }
  }

  deinit {
    // Never recursively remove an unexpected replacement or a new sibling.
    if stage.isCurrent { rmdir(stage.root.path) }
  }

  func stageCapture(_ capture: ShelfImageInput, at staged: URL) throws {
    // The temporary root can contain system aliases such as /var. Create
    // the file relative to the directory we already opened and verified.
    guard stage.isCurrent, staged == active, captureStream == nil
    else { throw ShelfRelocation.Failure.changed }
    let fd = openat(stage.descriptor, staged.lastPathComponent,
                    O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
    let stream = ImageWriteStream(FileHandle(fileDescriptor: fd, closeOnDealloc: true))
    captureStream = stream
    try stream.copyCapture(capture)
  }

  func publish(_ target: URL, progress: (Int) throws -> Void,
               write: (URL) throws -> Void, verify: () throws -> Void) throws {
    let name = target.lastPathComponent
    guard active == nil, destination.isCurrent, stage.isCurrent else { throw ShelfRelocation.Failure.changed }
    let staged = stage.root.appendingPathComponent(UUID().uuidString)
    active = staged
    var ready = stat()
    var published = false
    defer {
      if !published {
        var owned = ready, current = stat()
        if let captureStream { _ = fstat(captureStream.handle.fileDescriptor, &owned) }
        if fstatat(stage.descriptor, staged.lastPathComponent, &current, AT_SYMLINK_NOFOLLOW) == 0,
          ShelfRelocation.matches(owned, current) {
          unlinkat(stage.descriptor, staged.lastPathComponent, 0)
        }
      }
      try? captureStream?.handle.close()
      captureStream = nil
      active = nil
    }
    try write(staged)
    if let captureStream {
      ready = try captureStream.seal().revision
    } else if fstatat(stage.descriptor, staged.lastPathComponent, &ready, AT_SYMLINK_NOFOLLOW) != 0 {
      throw ShelfRelocation.Failure.changed
    }

    guard stage.isCurrent, destination.isCurrent else { throw ShelfRelocation.Failure.changed }
    if captureStream != nil {
      var current = stat()
      guard fstatat(stage.descriptor, staged.lastPathComponent, &current, AT_SYMLINK_NOFOLLOW) == 0,
        ShelfRelocation.matches(ready, current) else { throw ShelfRelocation.Failure.changed }
    }
    try Task.checkCancellation()
    guard renameatx_np(stage.descriptor, staged.lastPathComponent, destination.descriptor, name,
                       UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0 else {
      let code = errno
      if code == EEXIST || code == ENOTEMPTY { throw CocoaError(.fileWriteFileExists) }
      throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
    published = true

    // After the rename, verify through the held directory even if its visible
    // path moved. Count verified copies before reporting any change to that
    // path. Neither cancellation nor a move should hide an existing copy.
    func verifyName(_ revision: stat, moved: Bool) throws -> stat {
      var current = stat()
      guard fstatat(destination.descriptor, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
        current.st_dev == revision.st_dev, current.st_ino == revision.st_ino,
        current.st_size == revision.st_size, current.st_mtimespec.tv_sec == revision.st_mtimespec.tv_sec,
        current.st_mtimespec.tv_nsec == revision.st_mtimespec.tv_nsec,
        captureStream == nil || ShelfRelocation.matches(revision, current, moved: moved)
      else { throw ShelfRelocation.Failure.changed }
      return current
    }
    let named = try verifyName(ready, moved: true)
    try verify()
    _ = try verifyName(named, moved: false)
    completed += 1
    try progress(completed)
    guard destination.isCurrent else { throw ShelfRelocation.Failure.changed }
  }
}
