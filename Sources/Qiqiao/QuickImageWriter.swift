import Darwin
import Foundation

enum QuickImageWriter {
  @concurrent static func write(_ data: Data, in directory: URL, stem: String, suffix: String)
    async throws -> URL
  {
    try publish(data, in: directory, stem: stem, suffix: suffix)
  }

  // QuickFolder already runs on its I/O executor. Pin the chosen folder
  // without another suspension after resolving its bookmark.
  static func publish(
    _ data: Data, in directory: URL, stem: String, suffix: String,
    beforeRename: (URL) throws -> Void = { _ in }, afterRename: (URL) throws -> Void = { _ in }
  ) throws -> URL {
    try Task.checkCancellation()
    guard directory.isFileURL, !directory.path.utf8.contains(0), !data.isEmpty,
      !stem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, stem != ".", stem != "..",
      stem.rangeOfCharacter(from: .controlCharacters.union(CharacterSet(charactersIn: "/\\:")))
        == nil,
      !suffix.isEmpty,
      suffix.utf8.allSatisfy({
        (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
      })
    else { throw POSIXError(.EINVAL) }

    let temporary = ".qiqiao-" + UUID().uuidString
    let staged = directory.appendingPathComponent(temporary, isDirectory: false)
    let entry = try ShelfRelocation.Entry(staged)
    let folder = try entry.openDirectory()
    defer { close(folder) }
    let fd = openat(folder, temporary, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw failure(errno) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var cleanup = true
    func ownsTemporary(links: nlink_t) -> Bool {
      var held = stat()
      guard fstat(fd, &held) == 0, let named = try? entry.info(in: folder) else { return false }
      return held.st_nlink == links && named.st_nlink == links
        && held.st_dev == named.st_dev && held.st_ino == named.st_ino
    }
    defer {
      // A failed write may have been moved or replaced while suspended.
      if cleanup, ownsTemporary(links: 1) { unlinkat(folder, temporary, 0) }
      try? file.close()
    }
    let stream = ImageWriteStream(file)
    var start = data.startIndex
    while start < data.endIndex {
      let end = start + min(1 << 20, data.endIndex - start)
      try stream.write(contentsOf: data[start..<end])
      start = end
    }
    let ready = try stream.seal()
    try beforeRename(staged)
    var index = 1
    while true {
      try Task.checkCancellation()
      let name = (index == 1 ? stem : "\(stem) \(index)") + "." + suffix
      index += 1
      var item = stat()
      if fstatat(folder, name, &item, AT_SYMLINK_NOFOLLOW) == 0 { continue }
      guard errno == ENOENT else { throw failure(errno) }
      try entry.checkDirectory(folder)
      guard ShelfRelocation.matches(ready.revision, try entry.info(in: folder)) else {
        throw ShotSaveDestination.Failure.changed
      }
      try Task.checkCancellation()
      let flags = UInt32(RENAME_EXCL)
      if renameatx_np(folder, temporary, folder, name, flags) != 0 {
        let code = errno
        if code == EEXIST || code == ENOTEMPTY { continue }
        guard code == ENOTSUP || code == EINVAL || code == ENOSYS else { throw failure(code) }
        // Older filesystems may only support exclusive hard linking. Remove
        // the private name only if both links still refer to our open file.
        if linkat(folder, temporary, folder, name, 0) != 0 {
          if errno == EEXIST { continue }
          throw failure(errno)
        }
        guard ownsTemporary(links: 2), fstatat(folder, name, &item, AT_SYMLINK_NOFOLLOW) == 0,
          item.st_dev == ready.revision.st_dev, item.st_ino == ready.revision.st_ino,
          unlinkat(folder, temporary, 0) == 0 else { throw ShotSaveDestination.Failure.changed }
      }
      cleanup = false
      let output = directory.appendingPathComponent(name, isDirectory: false)
      var verified = false
      do {
        try afterRename(output)
        try ready.verifyPublished(in: folder, name: name, held: file)
        verified = true
        try entry.checkDirectory(folder)
        return output
      } catch {
        // Do not undo a late cancellation or delete a receiver's replacement.
        if fstatat(folder, name, &item, AT_SYMLINK_NOFOLLOW) == 0,
          ShotSaveDestination.owns(ready.revision, item),
          renameatx_np(folder, name, folder, temporary, flags) == 0 {
          cleanup = verified
          if !verified, let retained = ShotSaveDestination.ownedURL(in: folder, name: temporary, revision: ready.revision) {
            throw ShotSaveDestination.Failure.unverified(retained)
          }
        } else if let retained = ShotSaveDestination.ownedURL(in: folder, name: name, revision: ready.revision) {
          throw ShotSaveDestination.Failure.unverified(retained)
        }
        throw ShotSaveDestination.Failure.changed
      }
    }
  }

  private static func failure(_ code: Int32) -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
  }
}
