import Darwin
import Foundation

struct ClipAttachmentRestore: Sendable {
  let folder: URL
  let destinations: [Data: URL]
  private let parent: URL
  private let assets: [ClipAttachment]

  private enum Failure: String, LocalizedError {
    case reference = "附件引用无效或重复，请检查备份包"
    case limit = "最多恢复 256 个附件，合计不超过 16 MiB"
    case folder = "请选择本机可写的普通文件夹，不能使用链接"
    case occupied = "恢复目录已存在，未覆盖原内容，请重新选择位置"
    case write = "无法完整写入附件，请检查目录权限与可用空间"
    case changed = "恢复位置或附件已变化，未发布本次恢复"
    var errorDescription: String? { rawValue }
  }

  // Build the remapping before import confirmation. Never probe the old paths.
  init(_ assets: [ClipAttachment], parent: URL) throws {
    guard !assets.isEmpty else { throw Failure.reference }
    guard assets.count <= 256 else { throw Failure.limit }
    var remaining = 16 * 1024 * 1024
    guard parent.baseURL == nil, Self.path(parent) != nil else { throw Failure.folder }
    let folder = parent.appendingPathComponent("七巧恢复附件-" + UUID().uuidString, isDirectory: true)
    var used = Set<String>()
    var destinations = [Data: URL]()
    for asset in assets {
      try Task.checkCancellation()
      guard asset.bytes.count <= remaining else { throw Failure.limit }
      remaining -= asset.bytes.count
      guard destinations[asset.reference] == nil,
        asset.reference.count <= 16 * 1024,
        let text = String(data: asset.reference, encoding: .utf8),
        let url = URL(string: text, encodingInvalidCharacters: false), !url.hasDirectoryPath,
        let path = Self.path(url), !path.hasPrefix("/.file/id="),
        let component = path.split(separator: "/").last
      else { throw Failure.reference }
      let name = Self.allocate(String(component), used: &used)
      destinations[asset.reference] = folder.appendingPathComponent(name, isDirectory: false)
    }
    self.parent = parent
    self.folder = folder
    self.destinations = destinations
    self.assets = assets
  }

  private static func path(_ url: URL) -> String? {
    guard url.isFileURL, url.host?.isEmpty != false || url.host?.lowercased() == "localhost",
      url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil
    else { return nil }
    let encoded = url.path(percentEncoded: true)
    guard encoded.hasPrefix("/"), !encoded.hasPrefix("//"), !encoded.lowercased().contains("%2f"),
      let path = encoded.removingPercentEncoding, !path.utf8.contains(0),
      !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
    else { return nil }
    return path
  }

  private static func allocate(_ original: String, used: inout Set<String>) -> String {
    let forbidden = CharacterSet.controlCharacters.union(.newlines)
      .union(CharacterSet(charactersIn: "/\\:"))
    let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))
    let clean = original.components(separatedBy: forbidden).joined(separator: "_")
      .trimmingCharacters(in: trim).precomposedStringWithCanonicalMapping
    let ext = (clean as NSString).pathExtension
    let suffix = ext.isEmpty || ext.utf8.count > 240 ? "" : "." + ext
    let stem = suffix.isEmpty ? clean : (clean as NSString).deletingPathExtension
    var number = 1
    while true {
      let tail = (number == 1 ? "" : " \(number)") + suffix
      var base = ""
      for character in stem {
        guard base.utf8.count + character.utf8.count + tail.utf8.count <= 255 else { break }
        base.append(character)
      }
      let name = (base.isEmpty ? "附件" : base) + tail
      let key = name.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
      if used.insert(key).inserted { return name }
      number += 1
    }
  }

  func publish() throws {
    try Task.checkCancellation()
    let scoped = parent.startAccessingSecurityScopedResource()
    defer { if scoped { parent.stopAccessingSecurityScopedResource() } }
    do { try stageAndPublish() }
    catch is CancellationError { throw CancellationError() }
    catch let error as Failure { throw error }
    catch { throw Failure.write }
  }

  private func stageAndPublish() throws {
    guard let raw = Self.path(parent) else { throw Failure.folder }
    let path = raw.hasPrefix("/tmp/") || raw.hasPrefix("/var/") ? "/private" + raw : raw
    let flags = O_DIRECTORY | O_NOFOLLOW_ANY | O_RDONLY | O_CLOEXEC
    let root = open(path, flags)
    guard root >= 0 else { throw Failure.folder }
    defer { close(root) }
    func checkRoot() throws {
      let current = open(path, flags)
      guard current >= 0 else { throw Failure.folder }
      defer { close(current) }
      var actual = stat(), expected = stat()
      guard fstat(current, &actual) == 0, fstat(root, &expected) == 0,
        actual.st_dev == expected.st_dev, actual.st_ino == expected.st_ino
      else { throw Failure.changed }
    }
    let location = URL(fileURLWithPath: path, isDirectory: true)
    guard try location.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true
    else { throw Failure.folder }
    try checkRoot()
    let stage = ".qiqiao-" + UUID().uuidString
    guard mkdirat(root, stage, 0o700) == 0 else { throw Failure.write }
    var directory = stat()
    guard fstatat(root, stage, &directory, AT_SYMLINK_NOFOLLOW) == 0,
      directory.st_mode & S_IFMT == S_IFDIR else { throw Failure.changed }
    var published = false
    defer {
      if !published, Self.matches(root, stage, directory) {
        unlinkat(root, stage, AT_REMOVEDIR)
      }
    }
    let fd = openat(root, stage, flags)
    guard fd >= 0 else { throw Failure.write }
    defer { close(fd) }
    var opened = stat()
    guard fstat(fd, &opened) == 0, opened.st_dev == directory.st_dev,
      opened.st_ino == directory.st_ino else { throw Failure.changed }
    var files: [String: stat] = [:]
    defer {
      if !published {
        // Do not remove substituted entries or recursively delete unknown files.
        for (name, info) in files where Self.matches(fd, name, info) { unlinkat(fd, name, 0) }
      }
    }
    for asset in assets {
      try Task.checkCancellation()
      guard let name = destinations[asset.reference]?.lastPathComponent,
        !name.isEmpty, !name.hasPrefix("."), !name.utf8.contains(47), !name.utf8.contains(0)
      else { throw Failure.reference }
      try Self.write(asset.bytes, name: name, directory: fd, files: &files)
    }
    guard Self.countEntries(fd) == assets.count else {
      throw Failure.changed
    }
    for (name, info) in files where !Self.matches(fd, name, info, verifyFile: true) {
      throw Failure.changed
    }
    try checkRoot()
    guard Self.matches(root, stage, directory) else { throw Failure.changed }
    try Task.checkCancellation()
    guard renameatx_np(root, stage, root, folder.lastPathComponent,
      UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0 else {
      throw errno == EEXIST || errno == ENOTEMPTY ? Failure.occupied : Failure.write
    }
    published = true
  }

  private static func countEntries(_ fd: Int32) -> Int? {
    let copy = dup(fd)
    guard copy >= 0 else { return nil }
    guard let stream = fdopendir(copy) else { close(copy); return nil }
    defer { closedir(stream) }
    var count = 0
    errno = 0
    while let entry = readdir(stream) {
      let value = entry.pointee
      if value.d_name.0 == 46 && (value.d_namlen == 1 || (value.d_namlen == 2 && value.d_name.1 == 46)) {
        continue
      }
      count += 1
    }
    return errno == 0 ? count : nil
  }

  private static func matches(_ fd: Int32, _ name: String, _ info: stat, verifyFile: Bool = false) -> Bool {
    var current = stat()
    guard fstatat(fd, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
      current.st_dev == info.st_dev, current.st_ino == info.st_ino else { return false }
    guard verifyFile else { return true }
    return current.st_mode & S_IFMT == S_IFREG && current.st_nlink == 1
      && current.st_mode & 0o7777 == 0o600 && current.st_size == info.st_size
      && current.st_ctimespec.tv_sec == info.st_ctimespec.tv_sec
      && current.st_ctimespec.tv_nsec == info.st_ctimespec.tv_nsec
  }

  private static func write(_ bytes: Data, name: String, directory: Int32, files: inout [String: stat]) throws {
    let fd = openat(directory, name, O_RDWR | O_EXCL | O_CREAT | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw Failure.write }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw Failure.write }
    files[name] = info
    guard fchmod(fd, 0o600) == 0 else { throw Failure.write }
    let block = 1024 * 1024
    var index = bytes.startIndex
    while index < bytes.endIndex {
      try Task.checkCancellation()
      let end = min(bytes.endIndex, index + block)
      try file.write(contentsOf: bytes[index..<end])
      index = end
    }
    try file.synchronize()
    guard fstat(fd, &info) == 0, info.st_size == bytes.count else { throw Failure.write }
    files[name] = info
    try file.seek(toOffset: 0)
    index = bytes.startIndex
    while index < bytes.endIndex {
      try Task.checkCancellation()
      guard let chunk = try file.read(upToCount: min(block, bytes.endIndex - index)),
        !chunk.isEmpty, chunk == bytes[index..<(index + chunk.count)] else { throw Failure.changed }
      index += chunk.count
    }
    try file.close()
  }
}
