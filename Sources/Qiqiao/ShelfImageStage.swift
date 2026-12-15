import CoreGraphics
import Darwin
import Foundation

/// One export owns a private staging directory, never all entries at a pathname.
/// Keep both directories open across progress callbacks and user cancellation.
final class ShelfImageStage {
  private let parent: Int32
  private let folder: Int32
  private let root: URL
  private let url: URL
  private var files: [String: stat] = [:]
  private var published = false

  init(in destination: URL) throws {
    guard destination.isFileURL, ["", "localhost"].contains(destination.host ?? ""),
      destination.path.hasPrefix("/"), !destination.path.utf8.contains(0)
    else { throw ShelfImages.Failure.configuration }
    root = destination.resolvingSymlinksInPath().standardizedFileURL
    let name = ".七巧-" + UUID().uuidString
    url = root.appendingPathComponent(name, isDirectory: true)
    let flags = O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC
    // A drop folder may allow searching and creating entries but not listing
    // them. We only enumerate our own private subdirectory.
    var base = open(root.path, flags)
    if base < 0 && errno == EACCES {
      base = open(root.path, O_SEARCH | O_NOFOLLOW | O_CLOEXEC)
    }
    guard base >= 0 else { throw CocoaError(.fileWriteNoPermission) }
    guard mkdirat(base, name, 0o700) == 0 else {
      close(base)
      throw CocoaError(.fileWriteUnknown)
    }
    let stage = openat(base, name, flags)
    guard stage >= 0 else {
      close(base)
      throw CocoaError(.fileWriteNoPermission)
    }
    parent = base
    folder = stage
  }

  private var current: Bool {
    var held = stat(), named = stat()
    return fstat(parent, &held) == 0 && lstat(root.path, &named) == 0
      && held.st_dev == named.st_dev && held.st_ino == named.st_ino
      && ownsStage
  }

  private var ownsStage: Bool {
    var held = stat(), named = stat()
    return fstat(folder, &held) == 0
      && fstatat(parent, url.lastPathComponent, &named, AT_SYMLINK_NOFOLLOW) == 0
      && held.st_dev == named.st_dev && held.st_ino == named.st_ino
  }

  private func matches(_ name: String, _ original: stat) -> Bool {
    var item = stat()
    return fstatat(folder, name, &item, AT_SYMLINK_NOFOLLOW) == 0
      && item.st_mode & S_IFMT == S_IFREG && item.st_nlink == 1
      && item.st_dev == original.st_dev && item.st_ino == original.st_ino
      && item.st_size == original.st_size
      && item.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec
      && item.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec
  }

  deinit {
    defer { close(folder); close(parent) }
    guard !published else { return }
    for (name, item) in files where matches(name, item) {
      unlinkat(folder, name, 0)
    }
    // A renamed parent is still the same open directory. Never remove a
    // substitute at either pathname. AT_REMOVEDIR also requires an empty stage.
    if ownsStage { unlinkat(parent, url.lastPathComponent, AT_REMOVEDIR) }
  }

  private func create(_ name: String) throws -> FileHandle {
    try Task.checkCancellation()
    guard current, !name.isEmpty, !name.utf8.contains(0), !name.utf8.contains(47)
    else { throw ShelfImages.Failure.changed }
    let fd = openat(folder, name, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  }

  private func finish(_ file: FileHandle, as name: String) throws {
    var item = stat()
    guard fstat(file.fileDescriptor, &item) == 0 else { throw CocoaError(.fileWriteUnknown) }
    files[name] = item
    try file.close()
  }

  func write(_ data: Data, as name: String) throws {
    let file = try create(name)
    do { try file.write(contentsOf: data) }
    catch { try? finish(file, as: name); throw error }
    try finish(file, as: name)
  }

  private final class Stream {
    let handle: FileHandle
    var failed = false
    init(_ handle: FileHandle) { self.handle = handle }
  }

  // Stream the encoder to an exclusive file even if the directory is moved
  // while a progress callback runs. A short write must fail the entire export.
  func encode(_ name: String, using render: (CGDataConsumer) async throws -> Void) async throws {
    let stream = Stream(try create(name))
    do {
      var callbacks = CGDataConsumerCallbacks(putBytes: { info, bytes, count in
        guard let info else { return 0 }
        let stream = Unmanaged<Stream>.fromOpaque(info).takeUnretainedValue()
        guard !stream.failed else { return 0 }
        var offset = 0
        while offset < count {
          let written = Darwin.write(stream.handle.fileDescriptor, bytes.advanced(by: offset), count - offset)
          if written < 0 && errno == EINTR { continue }
          if written <= 0 { stream.failed = true; break }
          offset += written
        }
        return offset
      }, releaseConsumer: nil)
      guard let consumer = CGDataConsumer(
        info: Unmanaged.passUnretained(stream).toOpaque(), cbks: &callbacks)
      else { throw CocoaError(.fileWriteUnknown) }
      try await render(consumer)
      guard !stream.failed else { throw CocoaError(.fileWriteUnknown) }
      try stream.handle.synchronize()
    } catch {
      try? finish(stream.handle, as: name)
      throw error
    }
    try finish(stream.handle, as: name)
  }

  func verifiedFile(_ name: String) throws -> URL {
    guard current, let item = files[name], matches(name, item) else { throw ShelfImages.Failure.changed }
    return url.appendingPathComponent(name)
  }

  func publish(stem: String, suffix: String? = nil) throws -> URL {
    try Task.checkCancellation()
    guard current, !files.isEmpty, files.allSatisfy({ matches($0.key, $0.value) }),
      try FileManager.default.contentsOfDirectory(atPath: url.path).count == files.count
    else { throw ShelfImages.Failure.changed }
    let source = suffix.map { stem + "." + $0 } ?? url.lastPathComponent
    let directory = suffix == nil
    var index = 1
    while true {
      try Task.checkCancellation()
      guard current, directory || files[source].map({ matches(source, $0) }) == true
      else { throw ShelfImages.Failure.changed }
      let name = stem + (index == 1 ? "" : " " + String(index)) + (suffix.map { "." + $0 } ?? "")
      if renameatx_np(directory ? parent : folder, source, parent, name, UInt32(RENAME_EXCL)) == 0 {
        published = directory
        if !directory { files.removeValue(forKey: source) }
        return root.appendingPathComponent(name, isDirectory: directory)
      }
      guard errno == EEXIST || errno == ENOTEMPTY else { throw CocoaError(.fileWriteUnknown) }
      index += 1
    }
  }
}
