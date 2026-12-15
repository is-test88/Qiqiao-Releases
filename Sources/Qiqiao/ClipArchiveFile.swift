import Darwin
import Foundation

enum ClipArchiveFile {
  private enum Failure: String, LocalizedError {
    case invalid = "请选择已下载到本机的普通文件，不能使用链接或目录"
    case size = "备份包不能为空或超过 96 MiB"
    case attachmentSize = "附件内容合计不能超过 16 MiB，请减少所选文件"
    case attachmentRead = "无法读取附件，请检查本机文件和读取权限"
    case attachmentChanged = "读取时附件发生变化，请重新选择"
    case exists = "同名文件已存在，请换一个名称，原文件已保留"
    case read = "无法读取备份包，请检查文件和读取权限"
    case write = "无法安全保存备份包，请选择其他位置或检查写入权限"
    case changed = "备份包已变化或读回校验失败，请重新选择"
    var errorDescription: String? { rawValue }
  }

  private static let block = 1024 * 1024

  static func read(_ url: URL) throws -> Data {
    try read(url, limit: ClipArchiveCipher.byteLimit, attachment: false, afterRead: {})
  }

  static func readAttachment(
    _ url: URL, limit: Int, afterRead: () throws -> Void = {}
  ) throws -> Data {
    do {
      return try read(url, limit: limit, attachment: true, afterRead: afterRead)
    } catch Failure.changed { throw Failure.attachmentChanged }
    catch Failure.read { throw Failure.attachmentRead }
  }

  private static func read(
    _ url: URL, limit: Int, attachment: Bool, afterRead: () throws -> Void
  ) throws -> Data {
    try access(url, failure: .read) { path in
      var before = stat()
      guard lstat(path, &before) == 0 else { throw Failure.read }
      guard regular(before) else { throw Failure.invalid }
      guard before.st_size >= (attachment ? 0 : 1), before.st_size <= limit else {
        throw attachment ? Failure.attachmentSize : Failure.size
      }
      let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
      guard fd >= 0 else { throw Failure.read }
      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      defer { try? handle.close() }
      try verify(fd, path: path, expected: before)
      try requireLocal(path)
      if attachment {
        let file = URL(fileURLWithPath: path, isDirectory: false)
        guard try file.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile == false else {
          throw Failure.invalid
        }
      }
      let count = Int(before.st_size)
      var data = Data()
      data.reserveCapacity(count)
      while data.count < count {
        try Task.checkCancellation()
        guard let chunk = try handle.read(upToCount: min(block, count - data.count)),
          !chunk.isEmpty else { throw Failure.changed }
        data.append(chunk)
      }
      try afterRead()
      try verify(fd, path: path, expected: before)
      try Task.checkCancellation()
      return data
    }
  }

  static func write(_ data: Data, to url: URL) throws {
    guard !data.isEmpty, data.count <= ClipArchiveCipher.byteLimit else { throw Failure.size }
    try access(url, failure: .write) { path in
      var existing = stat()
      guard lstat(path, &existing) != 0 else { throw Failure.exists }
      guard errno == ENOENT else { throw Failure.write }
      // A save-panel grant may cover only the chosen name. Stage on the same
      // volume in a private system directory without requesting its parent.
      let folder = try FileManager.default.url(
        for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
      defer { rmdir(folder.path) }
      let stage = localPath(folder.appendingPathComponent(UUID().uuidString))
      let fd = open(stage, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
      guard fd >= 0 else { throw Failure.write }
      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      var published = false
      defer {
        var opened = stat()
        var remaining = stat()
        if !published, fstat(fd, &opened) == 0, lstat(stage, &remaining) == 0,
          opened.st_dev == remaining.st_dev, opened.st_ino == remaining.st_ino {
          unlink(stage)
        }
        try? handle.close()
      }
      try requireLocal(stage)
      var index = data.startIndex
      while index < data.endIndex {
        try Task.checkCancellation()
        let end = min(index + block, data.endIndex)
        try handle.write(contentsOf: data[index..<end])
        index = end
      }
      try handle.synchronize()
      var ready = stat()
      guard fstat(fd, &ready) == 0, regular(ready), ready.st_size == data.count else {
        throw Failure.changed
      }
      // Compare the bytes on the same descriptor before publishing. Never
      // delete a destination after publication, even on late cancellation.
      try handle.seek(toOffset: 0)
      index = data.startIndex
      while index < data.endIndex {
        try Task.checkCancellation()
        guard let chunk = try handle.read(upToCount: min(block, data.endIndex - index)),
          !chunk.isEmpty, chunk == data[index..<(index + chunk.count)] else {
          throw Failure.changed
        }
        index += chunk.count
      }
      try verify(fd, path: stage, expected: ready)
      try Task.checkCancellation()
      guard renamex_np(stage, path, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0 else {
        throw errno == EEXIST ? Failure.exists : Failure.write
      }
      published = true
    }
  }

  private static func regular(_ value: stat) -> Bool {
    value.st_mode & S_IFMT == S_IFREG && value.st_nlink == 1
      && value.st_flags & UInt32(SF_DATALESS) == 0
  }

  private static func verify(_ fd: Int32, path: String, expected: stat) throws {
    func matches(_ value: stat) -> Bool {
      regular(value) && value.st_dev == expected.st_dev && value.st_ino == expected.st_ino
        && value.st_size == expected.st_size
        && value.st_mtimespec.tv_sec == expected.st_mtimespec.tv_sec
        && value.st_mtimespec.tv_nsec == expected.st_mtimespec.tv_nsec
        && value.st_ctimespec.tv_sec == expected.st_ctimespec.tv_sec
        && value.st_ctimespec.tv_nsec == expected.st_ctimespec.tv_nsec
    }
    var opened = stat()
    var current = stat()
    guard fstat(fd, &opened) == 0, matches(opened), lstat(path, &current) == 0, matches(current)
    else { throw Failure.changed }
  }

  private static func requireLocal(_ path: String) throws {
    let file = URL(fileURLWithPath: path, isDirectory: false)
    guard try file.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true else {
      throw Failure.invalid
    }
  }

  private static func access<T>(_ url: URL, failure: Failure, _ body: (String) throws -> T) throws -> T {
    try Task.checkCancellation()
    let encoded = url.path(percentEncoded: true)
    guard url.isFileURL, url.host?.isEmpty != false, url.user == nil, url.password == nil,
      url.port == nil, url.query == nil, url.fragment == nil, !url.hasDirectoryPath,
      url.path.hasPrefix("/"), !url.path.utf8.contains(0),
      !url.pathComponents.contains(".."), !url.pathComponents.contains("."),
      !encoded.lowercased().contains("%2f"), encoded.removingPercentEncoding == url.path
    else { throw Failure.invalid }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    do { return try body(localPath(url)) }
    catch is CancellationError { throw CancellationError() }
    catch let error as Failure { throw error }
    catch { throw failure }
  }

  private static func localPath(_ url: URL) -> String {
    let path = url.path
    return path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
  }
}
