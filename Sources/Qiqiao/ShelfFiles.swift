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
    return try digest(of: handle)
  }

  private static func digest(of handle: FileHandle) throws -> Data {
    var hasher = SHA256()
    while true {
      let more = try autoreleasepool {
        guard let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty else { return false }
        hasher.update(data: chunk)
        return true
      }
      if !more { break }
    }
    return Data(hasher.finalize())
  }

  private static func verifyFileCopy(source: URL, name: String, in directory: Int32) throws {
    var srcInfo = stat(), dstInfo = stat()
    guard lstat(source.path, &srcInfo) == 0 else { throw ShelfRelocation.Failure.changed }
    guard faccessat(directory, name, R_OK, 0) == 0 else { throw VerificationFailed() }
    guard srcInfo.st_mode & S_IFMT == S_IFREG else { return }
    let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { throw VerificationFailed() }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    guard fstat(fd, &dstInfo) == 0, dstInfo.st_mode & S_IFMT == S_IFREG,
      srcInfo.st_size == dstInfo.st_size,
      try digest(of: source) == digest(of: handle)
    else { throw VerificationFailed() }
  }

  // fileExists follows links. Even a dangling link already occupies its name.
  private static func requireVacant(_ url: URL) throws {
    var entry = stat()
    if lstat(url.path, &entry) == 0 { throw CocoaError(.fileWriteFileExists) }
    guard errno == ENOENT else { throw CocoaError(.fileWriteNoPermission) }
  }

  static func targets(_ files: [URL], in directory: URL) throws -> [URL] {
    try targets(files, resolvedRoot: directory.resolvingSymlinksInPath().standardizedFileURL)
  }

  private static func targets(_ files: [URL], resolvedRoot root: URL) throws -> [URL] {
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
    var cancelled = false

    var message: String {
      if completed == total { return "已复制 \(completed)/\(total) 项，目标位置已变化，请在访达核对" }
      if cancelled { return "已取消，已复制 \(completed)/\(total) 项" }
      return "已复制 \(completed)/\(total) 项，操作中断。请检查目标文件夹后再试"
    }
  }

  typealias Writer = @Sendable (URL, URL) throws -> Void
  private static let copyItem: Writer = { try FileManager.default.copyItem(at: $0, to: $1) }

  @concurrent static func copy(
    _ files: [URL], to folder: URL, expecting identities: [ShelfFileIdentity]? = nil,
    destination: ShelfFileIdentity? = nil, captures: [URL: ShelfImageInput] = [:],
    write: Writer = copyItem
  ) async throws -> [URL] {
    try await copy(files, to: ShelfImageDestination(folder), expecting: identities,
                   destination: destination, captures: captures, write: write)
  }

  @concurrent static func copy(
    _ files: [URL], to folder: ShelfImageDestination, expecting identities: [ShelfFileIdentity]? = nil,
    destination: ShelfFileIdentity? = nil, captures: [URL: ShelfImageInput] = [:],
    progress: @Sendable (Int) throws -> Void = { _ in }, write: Writer = copyItem
  ) async throws -> [URL] {
    try Task.checkCancellation()
    guard folder.isCurrent else { throw ShelfRelocation.Failure.changed }
    if let destination, ShelfFileIdentity(folder.root) != destination { throw ShelfRelocation.Failure.changed }
    let expected = identities ?? files.compactMap(ShelfFileIdentity.init)
    guard expected.count == files.count else { throw ShelfRelocation.Failure.changed }
    let destinations = try targets(files, resolvedRoot: folder.root)
    let publication = try ShelfFilePublication(in: folder)
    do {
      for (index, target) in destinations.enumerated() {
        try Task.checkCancellation()
        let source = files[index]
        guard folder.isCurrent, ShelfFileIdentity(source) == expected[index]
        else { throw ShelfRelocation.Failure.changed }
        try requireVacant(target)
        try publication.publish(target, progress: progress) { staged in
          if let capture = captures[source] {
            guard capture.url == source else { throw ShelfRelocation.Failure.changed }
            try publication.stageCapture(capture, at: staged)
          } else {
            try write(source, staged)
          }
          guard ShelfFileIdentity(source) == expected[index] else { throw ShelfRelocation.Failure.changed }
        } verify: {
          try verifyFileCopy(source: source, name: target.lastPathComponent, in: folder.descriptor)
        }
      }
    } catch {
      // Never roll back by name in a directory the user or another app can edit.
      if publication.completed > 0 {
        throw Interrupted(completed: publication.completed, total: files.count, cancelled: error is CancellationError)
      }
      throw error
    }
    return destinations
  }

  static func archiveDestination(_ url: URL) throws -> ShotSaveDestination {
    do {
      return try ShotSaveDestination(url, replacingConfirmedFile: false)
    } catch {
      // Preserve the useful collision error, including a directory or dangling link.
      try requireVacant(url)
      throw error
    }
  }

  @concurrent static func archive(
    _ files: [URL], to url: URL, expecting identities: [ShelfFileIdentity]? = nil,
    captures: [URL: ShelfImageInput] = [:]
  ) async throws {
    try await archive(files, to: archiveDestination(url), expecting: identities, captures: captures)
  }

  @concurrent static func archive(
    _ files: [URL], to output: ShotSaveDestination, expecting identities: [ShelfFileIdentity]? = nil,
    captures: [URL: ShelfImageInput] = [:], beforePublish: @Sendable () throws -> Void = {}
  ) async throws {
    guard !files.isEmpty else { throw CocoaError(.fileWriteFileExists) }
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let stage = temp.appendingPathComponent("七巧暂存")
    try FileManager.default.createDirectory(
      at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: temp) }
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
    _ = try await copy(files, to: stage, expecting: identities, captures: captures)
    try Task.checkCancellation()
    let tempZip = temp.appendingPathComponent("archive.zip")
    try writeArchive(stage, to: tempZip)
    try ArchiveNames.normalize(tempZip)
    try Task.checkCancellation()
    // Map our private ZIP to avoid an archive-sized heap allocation. The save
    // destination keeps the panel grant and verifies the exclusive publication.
    let data = try Data(contentsOf: tempZip, options: .alwaysMapped)
    try beforePublish()
    try output.writeExclusiveVerified(data)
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
