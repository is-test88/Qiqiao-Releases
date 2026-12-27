import CoreGraphics
import Darwin
import Foundation

/// Bind the directory while the chooser still owns the selection, before a
/// task can suspend to check or encode the inputs. A pathname alone can be
/// redirected to a different folder while an export is waiting to start.
final class ShelfImageDestination: Sendable {
  private let selected: URL
  let descriptor: Int32
  let root: URL
  let access: ShelfAccess?

  init(_ destination: URL) throws {
    guard destination.isFileURL, ["", "localhost"].contains(destination.host ?? ""),
      destination.path.hasPrefix("/"), !destination.path.utf8.contains(0)
    else { throw ShelfImages.Failure.configuration }
    selected = destination
    access = ShelfAccess(destination)
    // A drop folder may allow searching and creating entries but not listing
    // them. We only enumerate our own private subdirectory.
    var base = open(destination.path, O_DIRECTORY | O_RDONLY | O_CLOEXEC)
    if base < 0 && errno == EACCES {
      base = open(destination.path, O_SEARCH | O_CLOEXEC)
    }
    guard base >= 0 else { throw CocoaError(.fileWriteNoPermission) }
    descriptor = base
    root = destination.resolvingSymlinksInPath().standardizedFileURL
    guard isCurrent else { throw ShelfImages.Failure.changed }
  }

  deinit { close(descriptor) }

  var isCurrent: Bool {
    var held = stat(), resolved = stat(), named = stat()
    return fstat(descriptor, &held) == 0 && held.st_mode & S_IFMT == S_IFDIR
      && lstat(root.path, &resolved) == 0
      && held.st_dev == resolved.st_dev && held.st_ino == resolved.st_ino
      && fstatat(AT_FDCWD, selected.path, &named, 0) == 0
      && held.st_dev == named.st_dev && held.st_ino == named.st_ino
  }
}

/// One export owns a private staging directory, never all entries at a pathname.
/// Keep both directories open across progress callbacks and user cancellation.
final class ShelfImageStage {
  private let destination: ShelfImageDestination
  private var parent: Int32 { destination.descriptor }
  private let folder: Int32
  private var url: URL
  private var files: [String: ImageWriteStream.Seal] = [:]
  private var published = false

  convenience init(in folder: URL) throws {
    try self.init(in: ShelfImageDestination(folder))
  }

  init(in destination: ShelfImageDestination) throws {
    try Task.checkCancellation()
    guard destination.isCurrent else { throw ShelfImages.Failure.changed }
    self.destination = destination
    let base = destination.descriptor
    let name = ".七巧-" + UUID().uuidString
    url = destination.root.appendingPathComponent(name, isDirectory: true)
    guard mkdirat(base, name, 0o700) == 0 else { throw CocoaError(.fileWriteUnknown) }
    let stage = openat(base, name, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard stage >= 0 else { throw CocoaError(.fileWriteNoPermission) }
    folder = stage
  }

  private var current: Bool {
    destination.isCurrent && ownsFolder(url.lastPathComponent)
  }

  private func ownsFolder(_ name: String) -> Bool {
    var held = stat(), named = stat()
    return fstat(folder, &held) == 0
      && fstatat(parent, name, &named, AT_SYMLINK_NOFOLLOW) == 0
      && held.st_dev == named.st_dev && held.st_ino == named.st_ino
  }

  private func matches(_ name: String, _ original: stat) -> Bool {
    var item = stat()
    return fstatat(folder, name, &item, AT_SYMLINK_NOFOLLOW) == 0
      && ShelfRelocation.matches(original, item)
  }

  deinit {
    defer { close(folder) }
    guard !published else { return }
    for (name, item) in files where matches(name, item.revision) {
      unlinkat(folder, name, 0)
    }
    // A renamed parent is still the same open directory. Never remove a
    // substitute at either pathname. AT_REMOVEDIR also requires an empty stage.
    if ownsFolder(url.lastPathComponent) { unlinkat(parent, url.lastPathComponent, AT_REMOVEDIR) }
  }

  private func create(_ name: String) throws -> FileHandle {
    try Task.checkCancellation()
    guard current, !name.isEmpty, !name.utf8.contains(0), !name.utf8.contains(47)
    else { throw ShelfImages.Failure.changed }
    let fd = openat(folder, name, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  }

  private func finish(_ stream: ImageWriteStream, as name: String) throws {
    let item = try stream.seal()
    guard current, matches(name, item.revision) else { throw ShelfImages.Failure.changed }
    try stream.handle.close()
    files[name] = item
  }

  private func discard(_ stream: ImageWriteStream, as name: String) {
    // Do not publish even if a client catches a write error and reuses us.
    var item = stat()
    if fstat(stream.handle.fileDescriptor, &item) == 0, matches(name, item) { unlinkat(folder, name, 0) }
    try? stream.handle.close()
  }

  func write(_ data: Data, as name: String) throws {
    let stream = ImageWriteStream(try create(name))
    do {
      try stream.write(contentsOf: data)
      try finish(stream, as: name)
    } catch {
      discard(stream, as: name)
      throw error
    }
  }

  func encode(_ name: String, using render: (CGDataConsumer) async throws -> Void) async throws {
    try await streamFile(name) { stream in
      var callbacks = CGDataConsumerCallbacks(putBytes: { info, bytes, count in
        guard let info else { return 0 }
        let sink = Unmanaged<ImageWriteStream>.fromOpaque(info).takeUnretainedValue()
        return sink.put(UnsafeRawBufferPointer(start: bytes, count: count))
      }, releaseConsumer: { info in
        if let info { Unmanaged<ImageWriteStream>.fromOpaque(info).release() }
      })
      let retained = Unmanaged.passRetained(stream)
      guard let consumer = CGDataConsumer(info: retained.toOpaque(), cbks: &callbacks) else {
        retained.release()
        throw CocoaError(.fileWriteUnknown)
      }
      try await render(consumer)
    }
  }

  func streamFile(_ name: String, using render: (ImageWriteStream) async throws -> Void) async throws {
    let stream = ImageWriteStream(try create(name))
    do {
      try await render(stream)
      try finish(stream, as: name)
    } catch {
      discard(stream, as: name)
      throw error
    }
  }

  func verifiedFile(_ name: String) throws -> URL {
    guard current, let item = files[name], matches(name, item.revision) else { throw ShelfImages.Failure.changed }
    return url.appendingPathComponent(name)
  }

  // Open an independent directory stream on the held folder for each pass.
  // A pathname lookup could enumerate a substitute, and dup shares its offset.
  private func verifyMembers(cancellable: Bool) throws {
    let fd = openat(folder, ".", O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw ShelfImages.Failure.changed }
    guard let directory = fdopendir(fd) else { close(fd); throw ShelfImages.Failure.changed }
    defer { closedir(directory) }
    var before = stat(), after = stat()
    guard fstat(folder, &before) == 0 else { throw ShelfImages.Failure.changed }
    var missing = Set(files.keys)
    while true {
      if cancellable { try Task.checkCancellation() }
      errno = 0
      guard let entry = readdir(directory) else {
        guard errno == 0 else { throw ShelfImages.Failure.changed }
        break
      }
      let length = Int(entry.pointee.d_namlen)
      let name = withUnsafeBytes(of: &entry.pointee.d_name) {
        String(validating: $0.prefix(length), as: UTF8.self)
      }
      guard let name else { throw ShelfImages.Failure.changed }
      if name == "." || name == ".." { continue }
      guard missing.remove(name) != nil, let item = files[name], matches(name, item.revision)
      else { throw ShelfImages.Failure.changed }
    }
    guard missing.isEmpty, fstat(folder, &after) == 0,
      before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
      before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
    else { throw ShelfImages.Failure.changed }
  }

  func publish(stem: String, suffix: String? = nil) throws -> URL {
    try publish(stem: stem, suffix: suffix, afterRename: { _ in })
  }

  private func withdrawDirectory(_ name: String, flags: UInt32) {
    // An unrelated item may now own the former stage name. A new private
    // name lets us withdraw a bad batch without overwriting that item.
    for hidden in [url.lastPathComponent, ".七巧-" + UUID().uuidString] {
      guard ownsFolder(name) else { return }
      if renameatx_np(parent, name, parent, hidden, flags) == 0 {
        guard ownsFolder(hidden) else { return }
        url = destination.root.appendingPathComponent(hidden, isDirectory: true)
        published = false
        return
      }
      guard errno == EEXIST || errno == ENOTEMPTY else { return }
    }
  }

  private var exclusive: UInt32 { UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY) }

  private func rename(stem: String, suffix: String?) throws -> URL {
    try Task.checkCancellation()
    guard current, !files.isEmpty else { throw ShelfImages.Failure.changed }
    let source = suffix.map { stem + "." + $0 } ?? url.lastPathComponent
    let directory = suffix == nil
    var index = 1
    while true {
      try Task.checkCancellation()
      let name = stem + (index == 1 ? "" : " " + String(index)) + (suffix.map { "." + $0 } ?? "")
      index += 1
      // Existing names, including dangling links, cost one lookup. Only
      // scan the whole batch once a free candidate is actually available.
      var occupied = stat()
      if fstatat(parent, name, &occupied, AT_SYMLINK_NOFOLLOW) == 0 { continue }
      guard errno == ENOENT else { throw CocoaError(.fileWriteUnknown) }
      try verifyMembers(cancellable: true)
      guard current, directory || files[source].map({ matches(source, $0.revision) }) == true
      else { throw ShelfImages.Failure.changed }
      try Task.checkCancellation()
      guard renameatx_np(directory ? parent : folder, source, parent, name, exclusive) == 0 else {
        if errno == EEXIST || errno == ENOTEMPTY { continue }
        throw CocoaError(.fileWriteUnknown)
      }

      return destination.root.appendingPathComponent(name, isDirectory: directory)
    }
  }

  func publish(stem: String, suffix: String? = nil, afterRename: (URL) -> Void) throws -> URL {
    if let suffix { return try publishFile(stem: stem, suffix: suffix, afterRename: afterRename).url }
    let result = try rename(stem: stem, suffix: nil)
    published = true
    afterRename(result)
    do {
      // The directory moved. None of its files did. A late cancellation
      // cannot abort verification or cause a duplicate retry.
      try verifyMembers(cancellable: false)
      guard ownsFolder(result.lastPathComponent), destination.isCurrent else { throw ShelfImages.Failure.changed }
      return result
    } catch {
      withdrawDirectory(result.lastPathComponent, flags: exclusive)
      throw error
    }
  }

  func publishFile(stem: String, suffix: String) throws -> ShelfImageInput {
    try publishFile(stem: stem, suffix: suffix, afterRename: { _ in })
  }

  private func publishFile(stem: String, suffix: String, afterRename: (URL) -> Void) throws -> ShelfImageInput {
    let result = try rename(stem: stem, suffix: suffix)
    let source = stem + "." + suffix, name = result.lastPathComponent
    guard let item = files.removeValue(forKey: source) else { throw ShelfImages.Failure.changed }
    afterRename(result)
    do {
      let revision = try item.verifyPublished(in: parent, name: name)
      guard destination.isCurrent else { throw ShelfImages.Failure.changed }
      return ShelfImageInput(verified: result, revision: revision)
    } catch {
      // Do not touch a receiver's replacement, or overwrite a new item
      // at the former stage name. Preserve a modified file out of view.
      var saved = stat()
      if ownsFolder(url.lastPathComponent),
        fstatat(parent, name, &saved, AT_SYMLINK_NOFOLLOW) == 0,
        ShotSaveDestination.owns(item.revision, saved) {
        _ = renameatx_np(parent, name, folder, source, exclusive)
      }
      throw error
    }
  }
}
