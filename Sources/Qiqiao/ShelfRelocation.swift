import Darwin
import Foundation

/// One original file, captured before the user chooses a destination.
/// The caller keeps any sandbox grants alive and excludes shelf-owned temporary items.
struct ShelfRelocation: Sendable {
  enum Failure: LocalizedError, Equatable {
    case invalid, unsupported, changed, occupied, volume, permission, unavailable, committed

    var errorDescription: String? {
      switch self {
      case .invalid: "请使用本机文件路径，并填写有效的文件名。"
      case .unsupported: "只能移动普通文件，不能移动目录、替身或链接。"
      case .changed: "原文件或所在文件夹已更改，请重新选择。"
      case .occupied: "目标位置已有同名项目，请换个名称或文件夹。"
      case .volume: "请选择原文件所在磁盘分区内的文件夹。"
      case .permission: "没有足够的权限，请确认原文件夹和目标文件夹均允许读写。"
      case .unavailable: "无法安全移动文件，请检查文件夹和磁盘状态。"
      case .committed: "移动已执行，但无法核对新位置。请先在访达中确认文件位置，避免重复操作。"
      }
    }

    static func system(_ code: Int32) -> Self {
      switch code {
      case EEXIST, ENOTEMPTY: .occupied
      case EXDEV: .volume
      case EPERM, EACCES, EROFS: .permission
      case ELOOP, EMLINK, EISDIR, ENOTDIR: .unsupported
      case ENAMETOOLONG: .invalid
      default: .unavailable
      }
    }
  }

  struct Directory: Sendable, Equatable {
    let device: dev_t
    let inode: ino_t

    init(_ folder: URL) throws {
      var value = stat()
      guard folder.isFileURL, lstat(folder.path, &value) == 0,
        value.st_mode & S_IFMT == S_IFDIR else { throw Failure.permission }
      device = value.st_dev
      inode = value.st_ino
    }
  }

  // Shared by single-image saves and relocation. Both operations must pin the
  // parent before asynchronous work, without following user-created symlinks.
  struct Entry: Sendable {
    let directory: String
    let name: String

    init(_ url: URL) throws {
      let path = url.path
      guard url.isFileURL, url.host?.isEmpty != false, url.user == nil, url.password == nil,
        url.port == nil, url.query == nil, url.fragment == nil, !url.hasDirectoryPath,
        path.hasPrefix("/"), !path.utf8.contains(0),
        url.path(percentEncoded: true).removingPercentEncoding == path,
        !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
        let slash = path.lastIndex(of: "/")
      else { throw Failure.invalid }
      name = String(path[path.index(after: slash)...])
      guard !name.utf8.contains(47), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { throw Failure.invalid }
      // Expand only the two standard macOS aliases. Never resolve arbitrary user symlinks.
      let prefix = path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" : ""
      directory = prefix + String(path[...slash])
    }

    func openDirectory() throws -> Int32 {
      var fd = open(directory, O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_EVTONLY)
      if fd < 0 && (errno == EACCES || errno == EPERM) {
        fd = open(directory, O_SEARCH | O_NOFOLLOW_ANY | O_CLOEXEC)
      }
      guard fd >= 0 else { throw Failure.system(errno) }
      return fd
    }

    func checkDirectory(_ fd: Int32) throws {
      let current = try openDirectory()
      defer { close(current) }
      var a = stat(), b = stat()
      guard fstat(fd, &a) == 0, fstat(current, &b) == 0,
        a.st_dev == b.st_dev, a.st_ino == b.st_ino
      else { throw Failure.changed }
    }

    func info(in fd: Int32) throws -> stat? {
      var info = stat()
      if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return info }
      if errno == ENOENT { return nil }
      throw Failure.system(errno)
    }
  }

  private let original: Entry
  private let parent: stat?
  private let revision: stat

  init(_ source: URL) throws {
    original = try Entry(source)
    var info = stat(), folder = stat()
    guard lstat(original.directory + original.name, &info) == 0 else {
      throw errno == ENOENT ? Failure.changed : Failure.system(errno)
    }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw Failure.unsupported }
    // A file grant can precede permission to inspect its parent.
    parent = lstat(original.directory, &folder) == 0 ? folder : nil
    revision = info
  }

  static func matches(_ revision: stat, _ info: stat?, moved: Bool = false) -> Bool {
    guard let info, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
      info.st_dev == revision.st_dev, info.st_ino == revision.st_ino,
      info.st_size == revision.st_size,
      info.st_mtimespec.tv_sec == revision.st_mtimespec.tv_sec,
      info.st_mtimespec.tv_nsec == revision.st_mtimespec.tv_nsec
    else { return false }
    // Only the renamed inode gets a new ctime. Children of a renamed
    // directory must still match their original revisions exactly.
    return moved || (info.st_ctimespec.tv_sec == revision.st_ctimespec.tv_sec
      && info.st_ctimespec.tv_nsec == revision.st_ctimespec.tv_nsec)
  }

  private func matches(_ info: stat?, moved: Bool) -> Bool {
    Self.matches(revision, info, moved: moved)
  }

  func matchesFile(_ url: URL) -> Bool {
    var info = stat()
    return url.isFileURL && lstat(url.path, &info) == 0 && matches(info, moved: false)
  }

  func matchesMovedFile(_ url: URL) -> Bool {
    var info = stat()
    return url.isFileURL && lstat(url.path, &info) == 0 && matches(info, moved: true)
  }

  func matchesMovedRevision(_ other: Self) -> Bool {
    matches(other.revision, moved: true)
  }

  /// For system APIs that accept only a URL, check the same pinned parent and
  /// file revision as a rename immediately before handing off the path.
  func checkedParent() throws -> Directory {
    let fd = try original.openDirectory()
    defer { close(fd) }
    var current = stat()
    guard fstat(fd, &current) == 0 else { throw Failure.system(errno) }
    if let parent {
      guard current.st_dev == parent.st_dev, current.st_ino == parent.st_ino
      else { throw Failure.changed }
    }
    let folder = try Directory(URL(fileURLWithPath: original.directory, isDirectory: true))
    guard folder.device == current.st_dev, folder.inode == current.st_ino,
      matches(try original.info(in: fd), moved: false) else { throw Failure.changed }
    let file = URL(fileURLWithPath: original.directory + original.name, isDirectory: false)
    guard let alias = try? file.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile
    else { throw Failure.unavailable }
    guard !alias else { throw Failure.unsupported }
    try original.checkDirectory(fd)
    guard matches(try original.info(in: fd), moved: false) else { throw Failure.changed }
    return folder
  }

  func move(to destination: URL, directory: Directory? = nil, afterRename: () -> Void = {}) throws {
    let target = try Entry(destination)
    let from = try original.openDirectory()
    defer { close(from) }
    if let parent {
      var current = stat()
      guard fstat(from, &current) == 0, current.st_dev == parent.st_dev,
        current.st_ino == parent.st_ino else { throw Failure.changed }
    }
    let to = try target.openDirectory()
    defer { close(to) }
    var folder = stat()
    guard fstat(to, &folder) == 0 else { throw Failure.system(errno) }
    if let directory {
      guard folder.st_dev == directory.device, folder.st_ino == directory.inode else { throw Failure.changed }
    }
    guard folder.st_dev == revision.st_dev else { throw Failure.volume }
    guard try target.info(in: to) == nil else { throw Failure.occupied }
    let file = URL(fileURLWithPath: original.directory + original.name, isDirectory: false)
    guard matches(try original.info(in: from), moved: false) else { throw Failure.changed }
    guard let alias = try? file.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile
    else { throw Failure.unavailable }
    guard !alias else { throw Failure.unsupported }
    try original.checkDirectory(from)
    try target.checkDirectory(to)
    try Task.checkCancellation()
    guard matches(try original.info(in: from), moved: false) else { throw Failure.changed }
    guard renameatx_np(from, original.name, to, target.name, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0
    else { throw Failure.system(errno) }

    // From here on, never retry, delete or undo by name. A concurrent writer may own either path.
    afterRename()
    do {
      try target.checkDirectory(to)
      guard matches(try target.info(in: to), moved: true) else { throw Failure.committed }
    } catch {
      throw Failure.committed
    }
  }
}
