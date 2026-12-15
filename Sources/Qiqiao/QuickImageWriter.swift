import Darwin
import Foundation

enum QuickImageWriter {
  @concurrent static func write(_ data: Data, in directory: URL, stem: String, suffix: String)
    async throws -> URL
  {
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

    // Pin the chosen folder for creation, publication and cleanup.
    let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
    guard folder >= 0 else { throw failure(errno) }
    defer { close(folder) }
    let temporary = ".qiqiao-" + UUID().uuidString
    let fd = openat(folder, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw failure(errno) }
    var cleanup = true
    defer { if cleanup { unlinkat(folder, temporary, 0) } }
    try stage(data, fd: fd)

    var index = 1
    while true {
      let name = (index == 1 ? stem : "\(stem) \(index)") + "." + suffix
      try Task.checkCancellation()
      // The exclusive rename is the commit point. Never undo a published file
      // on late cancellation, since another process could already own its name.
      if renameatx_np(folder, temporary, folder, name, UInt32(RENAME_EXCL)) == 0 {
        cleanup = false
        return directory.appendingPathComponent(name, isDirectory: false)
      }
      var code = errno
      if code == ENOTSUP || code == EINVAL || code == ENOSYS {
        // Older filesystems may offer atomic exclusive linking instead.
        if linkat(folder, temporary, folder, name, 0) == 0 {
          return directory.appendingPathComponent(name, isDirectory: false)
        }
        code = errno
      }
      guard code == EEXIST else { throw failure(code) }
      index += 1
    }
  }

  private static func stage(_ data: Data, fd: Int32) throws {
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    var start = data.startIndex
    while start < data.endIndex {
      try Task.checkCancellation()
      let end = start + min(1 << 20, data.endIndex - start)
      try file.write(contentsOf: data[start..<end])
      start = end
    }
    try Task.checkCancellation()
    try file.synchronize()
    try file.close()
  }

  private static func failure(_ code: Int32) -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
  }
}
