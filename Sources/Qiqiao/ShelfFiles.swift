import CryptoKit
import Darwin
import Foundation

enum ShelfFiles {
  struct VerificationFailed: Error, Equatable {}

  static func digest(of file: URL) throws -> Data {
    guard FileManager.default.isReadableFile(atPath: file.path) else {
      throw CocoaError(.fileReadNoPermission)
    }
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
      guard let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty else { break }
      hasher.update(data: chunk)
    }
    return Data(hasher.finalize())
  }

  private static func verifyFileCopy(source: URL, target: URL) throws {
    var srcInfo = stat()
    var dstInfo = stat()
    guard lstat(source.path, &srcInfo) == 0 else { throw ShelfRelocation.Failure.changed }
    guard lstat(target.path, &dstInfo) == 0,
      FileManager.default.isReadableFile(atPath: target.path)
    else { throw VerificationFailed() }
    guard srcInfo.st_mode & S_IFMT == S_IFREG else { return }
    guard dstInfo.st_mode & S_IFMT == S_IFREG, srcInfo.st_size == dstInfo.st_size else {
      throw VerificationFailed()
    }
    let expected = try digest(of: source)
    let actual = try digest(of: target)
    guard expected == actual else { throw VerificationFailed() }
  }
  // fileExists follows links. Even a dangling link already occupies its name.
  private static func requireVacant(_ url: URL) throws {
    var entry = stat()
    if lstat(url.path, &entry) == 0 { throw CocoaError(.fileWriteFileExists) }
    guard errno == ENOENT else { throw CocoaError(.fileWriteNoPermission) }
  }

  static func targets(_ files: [URL], in directory: URL) throws -> [URL] {
    let root = directory.resolvingSymlinksInPath().standardizedFileURL
    var names = Set<String>()
    return try files.map { file in
      let target = root.appendingPathComponent(file.lastPathComponent)
      let source = file.resolvingSymlinksInPath().standardizedFileURL
      guard file.isFileURL, root.isFileURL, !file.lastPathComponent.isEmpty, source.path != "/",
        !root.path.hasPrefix(source.path + "/"), root.path != source.path,
        names.insert(file.lastPathComponent.lowercased()).inserted
      else { throw CocoaError(.fileWriteFileExists) }
      try requireVacant(target)
      return target
    }
  }
  struct Interrupted: Error {
    let completed: Int
    let total: Int
    var message: String {
      "已复制 \(completed)/\(total) 项，操作中断。请检查目标文件夹后再试"
    }
  }

  @concurrent static func copy(
    _ files: [URL], to folder: URL, expecting identities: [ShelfFileIdentity]? = nil,
    destination: ShelfFileIdentity? = nil,
    write: @Sendable (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }
  ) async throws -> [URL] {
    let root = folder.resolvingSymlinksInPath().standardizedFileURL
    let directory = try ShelfRelocation.Directory(root)
    if let destination, ShelfFileIdentity(root) != destination { throw ShelfRelocation.Failure.changed }
    let expected = identities ?? files.compactMap(ShelfFileIdentity.init)
    guard expected.count == files.count else { throw ShelfRelocation.Failure.changed }
    let destinations = try targets(files, in: root)
    for (index, target) in destinations.enumerated() {
      do {
        try Task.checkCancellation()
        guard try ShelfRelocation.Directory(root) == directory,
          ShelfFileIdentity(files[index]) == expected[index]
        else { throw ShelfRelocation.Failure.changed }
        try requireVacant(target)
        try write(files[index], target)
        if (try? ShelfRelocation.Directory(root)) == directory {
          try verifyFileCopy(source: files[index], target: target)
        } else if files.count == 1 {
          throw ShelfRelocation.Failure.changed
        }
      } catch {
        // Never roll back by name in a directory the user or another app can edit.
        if index > 0 { throw Interrupted(completed: index, total: files.count) }
        throw error
      }
    }
    return destinations
  }
  @concurrent static func archive(
    _ files: [URL], to url: URL, expecting identities: [ShelfFileIdentity]? = nil
  ) async throws {
    guard !files.isEmpty else { throw CocoaError(.fileWriteFileExists) }
    try requireVacant(url)
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let stage = temp.appendingPathComponent("七巧暂存")
    try FileManager.default.createDirectory(
      at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: temp) }
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
    _ = try await copy(files, to: stage, expecting: identities)
    try Task.checkCancellation()
    let tempZip = temp.appendingPathComponent("archive.zip")
    try writeArchive(stage, to: tempZip)
    try ArchiveNames.normalize(tempZip)
    try Task.checkCancellation()
    try requireVacant(url)
    try FileManager.default.copyItem(at: tempZip, to: url)
  }
  // The upload URL is temporary and only valid inside the coordinator block.
  private static func writeArchive(_ stage: URL, to destination: URL) throws {
    var coordinationError: NSError?
    var result: Result<Void, Error>?
    NSFileCoordinator().coordinate(
      readingItemAt: stage, options: .forUploading, error: &coordinationError
    ) { archive in
      result = Result {
        try Task.checkCancellation()
        try FileManager.default.copyItem(at: archive, to: destination)
      }
    }
    if let coordinationError { throw coordinationError }
    guard let result else { throw CocoaError(.fileWriteUnknown) }
    try result.get()
  }
}
