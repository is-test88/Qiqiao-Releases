import Darwin
import Foundation
import Synchronization

/// Take this snapshot synchronously on the save panel's return. Keep the file
/// grant and the original directory open while image encoding is suspended.
struct ShotSaveDestination: Sendable {
  enum Failure: LocalizedError, Equatable {
    case changed, unavailable, outOfSpace, recovered(URL), recoveryPending(URL), unverified(URL)

    var recoveryURL: URL? {
      switch self {
      case .recovered(let url), .recoveryPending(let url), .unverified(let url): url
      case .changed, .unavailable, .outOfSpace: nil
      }
    }

    var errorDescription: String? {
      switch self {
      case .changed: "文件或文件夹已变化，请重新选择保存位置。"
      case .unavailable: "无法安全写入，请检查文件夹权限和可用空间。"
      case .outOfSpace: "目标磁盘空间不足，请清理空间或另选保存位置。"
      case .recovered: "目标文件已变化，原件已另外保留。请在访达中找回原件。"
      case .recoveryPending: "原件仅暂时保留。请立即在访达中将原件移到安全位置。"
      case .unverified: "文件写入后发生变化。保留的副本可能不完整，请在访达中核对。"
      }
    }
  }

  private typealias Entry = ShelfRelocation.Entry
  private struct ExistingFile: Hashable {
    let device: dev_t
    let inode: ino_t
  }
  private static let replacing = Mutex<Set<ExistingFile>>([])
  let url: URL
  private let access: ShelfAccess?
  private let target: Entry
  private let parent: FileHandle
  private let expected: stat?
  private var descriptor: Int32 { parent.fileDescriptor }

  init(_ url: URL, replacingConfirmedFile: Bool = true) throws {
    self.url = url
    target = try Entry(url)
    access = ShelfAccess(url)
    let fd = try target.openDirectory()
    parent = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    expected = try target.info(in: fd)
    if let expected {
      guard replacingConfirmedFile, expected.st_mode & S_IFMT == S_IFREG, expected.st_nlink == 1
      else { throw Failure.changed }
    }
  }

  private func verify() throws {
    do { try target.checkDirectory(descriptor) } catch { throw Failure.changed }
    let current = try target.info(in: descriptor)
    guard expected.map({ ShelfRelocation.matches($0, current) }) ?? (current == nil) else { throw Failure.changed }
  }

  @concurrent func write(_ data: Data) async throws {
    do {
      try publish(readBack: false) { try $0.write(contentsOf: data) }
    } catch let error as CocoaError where error.code == .fileWriteUnknown {
      // A capacity estimate alone must never block a real write. Ask only
      // after a failed stage was cleaned up, to offer a useful retry.
      if LocalStorage.hasSpace(on: descriptor, for: data.count) == false { throw Failure.outOfSpace }
      throw error
    }
  }

  /// The file-promise callback runs on its own I/O queue. Never replace an
  /// existing item there or acknowledge delivery before verifying the bytes.
  nonisolated func writeExclusiveVerified(_ data: Data) throws {
    try publish(readBack: true) { try $0.write(contentsOf: data) }
  }

  nonisolated func writeExclusiveVerified(capture: ShelfImageInput) throws {
    try publish(readBack: true) { try $0.copyCapture(capture) }
  }

  func publish(readBack: Bool, write: (ImageWriteStream) throws -> Void) throws {
    try publish(readBack: readBack, write: write, afterRename: { _ in })
  }

  func publish(
    readBack: Bool, recoveryDirectory: URL? = nil,
    write: (ImageWriteStream) throws -> Void, afterRename: (URL) -> Void
  ) throws {
    defer { withExtendedLifetime(access) {} }
    // All writes verify the stage. File promises additionally require an
    // unoccupied destination and verification at the name the receiver got.
    guard !readBack || expected == nil else { throw Failure.changed }
    try Task.checkCancellation()
    try verify()
    // A sandbox save-panel grant need not allow creation of arbitrary siblings.
    let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                             appropriateFor: url, create: true)
    let stage = try Entry(folder.appendingPathComponent(UUID().uuidString))
    let staging = try stage.openDirectory()
    defer {
      if (try? stage.checkDirectory(staging)) != nil { rmdir(folder.path) }
      close(staging)
    }
    let fd = openat(staging, stage.name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw Failure.unavailable }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var discard = true
    defer {
      // Never unlink an unrelated replacement of the private staging file.
      var owned = stat()
      if discard, fstat(fd, &owned) == 0, ShelfRelocation.matches(owned, try? stage.info(in: staging)) {
        unlinkat(staging, stage.name, 0)
      }
      try? handle.close()
    }
    let stream = ImageWriteStream(handle)
    try write(stream)
    guard stream.count > 0 else { throw Failure.unavailable }
    // Check the encoder's bytes before either a new name or a replacement
    // can be seen. Keep the descriptor open through the rename.
    let ready: ImageWriteStream.Seal
    do { ready = try stream.seal() }
    catch is ShelfImages.Failure { throw Failure.changed }
    // Two saves can both pass the last check before either swaps. A second
    // swap and rollback would change ctime while the first is reading back.
    // Claim only this original inode. No lock is held across file I/O.
    let claim = expected.map { ExistingFile(device: $0.st_dev, inode: $0.st_ino) }
    if let claim, !Self.replacing.withLock({ $0.insert(claim).inserted }) { throw Failure.changed }
    defer { if let claim { _ = Self.replacing.withLock { $0.remove(claim) } } }
    try verify()
    guard ShelfRelocation.matches(ready.revision, try stage.info(in: staging)) else { throw Failure.changed }
    try Task.checkCancellation()
    let flags = UInt32(RENAME_NOFOLLOW_ANY | (expected == nil ? RENAME_EXCL : RENAME_SWAP))
    guard renameatx_np(staging, stage.name, descriptor, target.name, flags) == 0 else {
      throw errno == EEXIST || errno == ENOENT ? Failure.changed : Failure.unavailable
    }
    discard = false
    // Keep the displaced item until the delivered bytes, the directory and
    // both ends of the exchange have all been checked.
    let displaced = expected == nil ? nil : (try? stage.info(in: staging))
    afterRename(url)
    var verified = false
    do {
      try ready.verifyPublished(in: descriptor, name: target.name, held: readBack ? nil : handle)
      verified = true
      try target.checkDirectory(descriptor)
      if let expected {
        guard let displaced, ShelfRelocation.matches(expected, displaced, moved: true),
          ShelfRelocation.matches(displaced, try stage.info(in: staging)) else { throw Failure.changed }
        unlinkat(staging, stage.name, 0)
      }
    } catch {
      // A writer can change size or mtime without changing ownership. For a
      // rollback use the pinned inode, never a content match or a path alone.
      let output = try? target.info(in: descriptor)
      let old = try? stage.info(in: staging)
      let canRestore = expected == nil || displaced.map { Self.owns($0, old) } == true
      if canRestore, Self.owns(ready.revision, output),
        renameatx_np(descriptor, target.name, staging, stage.name, flags) == 0 {
        if verified { discard = true; throw Failure.changed }
        throw preserve(stage, in: staging, revision: ready.revision, original: false,
                       recoveryDirectory: recoveryDirectory)
      }
      if let displaced, Self.owns(displaced, old) {
        // A receiver may have removed our file or installed a different one.
        // Restore only to an empty name. Never exchange its new file for ours.
        if output == nil, renameatx_np(staging, stage.name, descriptor, target.name,
                                      UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0 { throw Failure.changed }
        throw preserve(stage, in: staging, revision: displaced, original: true,
                       recoveryDirectory: recoveryDirectory)
      }
      if let retained = Self.ownedURL(in: descriptor, name: target.name, revision: ready.revision) {
        throw Failure.unverified(retained)
      }
      throw Failure.changed
    }
  }

  static func owns(_ original: stat, _ current: stat?) -> Bool {
    guard let current else { return false }
    return current.st_mode & S_IFMT == S_IFREG && current.st_nlink == 1
      && original.st_dev == current.st_dev && original.st_ino == current.st_ino
  }

  // Only used for exceptional recovery. Derive the path from the held
  // directory, so moving a parent never points Finder at its replacement.
  static func ownedURL(in folder: Int32, name: String, revision: stat) -> URL? {
    var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    return path.withUnsafeMutableBufferPointer { buffer in
      guard let base = buffer.baseAddress, fcntl(folder, F_GETPATH, base) == 0 else { return nil }
      let directory = URL(fileURLWithFileSystemRepresentation: base, isDirectory: true, relativeTo: nil)
      let url = directory.appendingPathComponent(name)
      var item = stat()
      guard lstat(url.path, &item) == 0, owns(revision, item) else { return nil }
      return url
    }
  }

  /// Prefer a name next to the file the user chose. A sandbox file grant
  /// may deny siblings, so fall back to the app's private recovery folder.
  /// The last resort is an explicit temporary URL, never a silent orphan.
  private func preserve(
    _ source: Entry, in staging: Int32, revision: stat, original: Bool, recoveryDirectory: URL?
  ) -> Failure {
    let label = original ? "七巧恢复原件-" : ".七巧-异常副本-"
    let ext = url.pathExtension
    let suffix = !ext.isEmpty && ext.count <= 16 && ext.utf8.allSatisfy {
      (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
    } ? "." + ext : ""
    let leaf = label + UUID().uuidString + suffix
    func move(into folder: Int32) -> URL? {
      guard Self.owns(revision, try? source.info(in: staging)),
        renameatx_np(staging, source.name, folder, leaf, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0
      else { return nil }
      return Self.ownedURL(in: folder, name: leaf, revision: revision)
    }
    if (try? target.checkDirectory(descriptor)) != nil, let saved = move(into: descriptor) {
      return original ? .recovered(saved) : .unverified(saved)
    }
    let recovery = recoveryDirectory ?? URL.applicationSupportDirectory
      .appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.qiqiao.preview", isDirectory: true)
      .appendingPathComponent("SaveRecovery", isDirectory: true)
    if (try? FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])) != nil,
      let entry = try? Entry(recovery.appendingPathComponent(leaf)), let folder = try? entry.openDirectory() {
      defer { close(folder) }
      if let saved = move(into: folder) {
        return original ? .recovered(saved) : .unverified(saved)
      }
    }
    guard let retained = Self.ownedURL(in: staging, name: source.name, revision: revision) else { return .changed }
    return original ? .recoveryPending(retained) : .unverified(retained)
  }
}
