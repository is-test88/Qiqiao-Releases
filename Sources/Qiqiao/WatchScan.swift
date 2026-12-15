import Darwin
import Foundation
import UniformTypeIdentifiers

struct WatchStamp: Equatable, Sendable {
  let identity: String
  let size: Int64
  let modifiedSeconds: Int64
  let modifiedNanoseconds: Int64

  fileprivate init?(_ info: stat) {
    guard info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0,
      info.st_flags & UInt32(UF_HIDDEN | SF_DATALESS | SF_RESTRICTED) == 0
    else { return nil }
    let birth = info.st_birthtimespec
    identity = "\(WatchScan.folderID(info)):\(birth.tv_sec):\(birth.tv_nsec)"
    size = info.st_size
    modifiedSeconds = Int64(info.st_mtimespec.tv_sec)
    modifiedNanoseconds = Int64(info.st_mtimespec.tv_nsec)
  }

  func matches(_ url: URL) -> Bool {
    guard WatchScan.localPath(url), WatchScan.visibleName(url.lastPathComponent) else {
      return false
    }
    var parent = stat()
    var info = stat()
    return lstat(url.deletingLastPathComponent().path, &parent) == 0
      && parent.st_mode & S_IFMT == S_IFDIR
      && lstat(url.path, &info) == 0 && WatchStamp(info) == self
      && !WatchScan.finderHiddenOrAlias(url)
  }
}

struct WatchScan: Sendable {
  let folderID: String
  let files: [URL: WatchStamp]

  private enum Failure: LocalizedError {
    case folder, volume, read, limit, changed
    var errorDescription: String? {
      switch self {
      case .folder: "请选择可读取的本地文件夹，不能选择符号链接"
      case .volume: "仅支持本地磁盘上的文件夹"
      case .read: "无法完整读取文件夹，请检查访问权限"
      case .limit: "文件夹内超过 10000 项，请选择较小的文件夹"
      case .changed: "文件夹已移动或替换，请重新选择"
      }
    }
  }

  static func folderID(_ info: stat) -> String { "\(info.st_dev):\(info.st_ino)" }

  fileprivate static func localPath(_ url: URL) -> Bool {
    url.isFileURL && (url.host?.isEmpty != false || url.host?.lowercased() == "localhost")
      && url.path.hasPrefix("/") && !url.path.utf8.contains(0)
  }

  private static let temporary: Set<String> = [
    "tmp", "temp", "part", "partial", "filepart", "download", "crdownload",
    "opdownload", "aria2", "icloud", "swp", "swo", "lock", "lck",
  ]

  fileprivate static func visibleName(_ name: String) -> Bool {
    guard !name.hasPrefix("."), !name.hasPrefix("~$"), !name.hasSuffix("~"),
      name != "Icon\r"
    else { return false }
    switch name.lowercased() {
    case "thumbs.db", "desktop.ini", "ehthumbs.db": return false
    default: break
    }
    return !temporary.contains((name as NSString).pathExtension.lowercased())
  }

  // Finder flags are big-endian at byte 8 of the 32-byte FinderInfo attribute.
  // Request metadata only, without resolving aliases or reading any file contents.
  fileprivate static func finderHiddenOrAlias(_ url: URL) -> Bool {
    var info = [UInt8](repeating: 0, count: 32)
    let length = getxattr(url.path, "com.apple.FinderInfo", &info, 32, 0, XATTR_NOFOLLOW)
    return length == 32 && info[8] & 0xc0 != 0
  }

  private static let prefixes = [
    "screenshot", "screen shot", "screen capture", "截屏", "截图", "屏幕截图", "屏幕快照",
    "螢幕截圖", "螢幕快照", "螢幕擷取畫面", "七巧截图",
  ]

  private static func screenshot(_ url: URL) -> Bool {
    let name = url.lastPathComponent.lowercased()
    if prefixes.contains(where: name.hasPrefix) { return true }
    var bytes = [UInt8](repeating: 0, count: 512)
    let length = getxattr(
      url.path, "com.apple.metadata:kMDItemIsScreenCapture",
      &bytes, 512, 0, XATTR_NOFOLLOW)
    guard length > 0 else { return false }
    let data = Data(bytes.prefix(length))
    if let value = try? PropertyListSerialization.propertyList(from: data, format: nil) as? NSNumber
    {
      return value.boolValue
    }
    return ["1", "true", "yes"].contains(String(decoding: data, as: UTF8.self).lowercased())
  }

  static func read(_ folder: URL, filter: WatchFilter, keyword: String) throws -> WatchScan {
    try Task.checkCancellation()
    var root = stat()
    guard localPath(folder), lstat(folder.path, &root) == 0, root.st_mode & S_IFMT == S_IFDIR,
      root.st_flags & UInt32(SF_DATALESS) == 0
    else { throw Failure.folder }
    let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw Failure.folder }
    guard let directory = fdopendir(fd) else {
      close(fd)
      throw Failure.folder
    }
    defer { closedir(directory) }
    let id = folderID(root)
    guard (try? folder.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true else {
      throw Failure.volume
    }
    guard fstat(fd, &root) == 0, folderID(root) == id else { throw Failure.changed }
    let phrase = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    var images: [String: Bool] = [:]
    var files: [URL: WatchStamp] = [:]
    var count = 0
    while true {
      try Task.checkCancellation()
      errno = 0
      guard let entry = readdir(directory) else {
        guard errno == 0 else { throw Failure.read }
        break
      }
      let length = Int(entry.pointee.d_namlen)
      let name = withUnsafeBytes(of: &entry.pointee.d_name) {
        String(validating: $0.prefix(length), as: UTF8.self)
      }
      guard let name else { throw Failure.read }
      if name == "." || name == ".." { continue }
      count += 1
      guard count <= 10_000 else { throw Failure.limit }
      guard visibleName(name),
        phrase.isEmpty
          || name.range(of: phrase, options: [.caseInsensitive, .widthInsensitive]) != nil
      else { continue }
      let ext = (name as NSString).pathExtension.lowercased()
      switch filter {
      case .all: break
      case .pdf: guard ext == "pdf" else { continue }
      case .images, .screenshots:
        if images[ext] == nil {
          images[ext] = !ext.isEmpty && UTType(filenameExtension: ext)?.conforms(to: .image) == true
        }
        guard images[ext] == true else { continue }
      }

      var info = stat()
      if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
        if errno == ENOENT { continue }  // Removed during this pass.
        throw Failure.read
      }
      guard info.st_dev == root.st_dev, let stamp = WatchStamp(info) else { continue }
      let url = folder.appendingPathComponent(name, isDirectory: false)
      guard !finderHiddenOrAlias(url), filter != .screenshots || screenshot(url) else { continue }
      files[url] = stamp
    }
    guard lstat(folder.path, &root) == 0, root.st_mode & S_IFMT == S_IFDIR,
      folderID(root) == id
    else { throw Failure.changed }
    return Self(folderID: id, files: files)
  }
}
