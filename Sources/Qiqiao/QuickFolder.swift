import Foundation

enum QuickFolder {
  private static func checkDirectory(_ directory: URL) throws {
    guard !directory.path.utf8.contains(0) else { throw CocoaError(.fileWriteInvalidFileName) }
    let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
    guard attributes[.type] as? FileAttributeType == .typeDirectory else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
  }

  static func bookmark(_ directory: URL) throws -> Data {
    guard directory.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
    // A user-selected URL can already be accessible when returned by the panel.
    let accessed = directory.startAccessingSecurityScopedResource()
    defer { if accessed { directory.stopAccessingSecurityScopedResource() } }
    try checkDirectory(directory)
    return try directory.bookmarkData(
      options: AppEnvironment.sandboxed ? [.withSecurityScope] : [],
      includingResourceValuesForKeys: nil, relativeTo: nil)
  }

  @concurrent static func save(
    _ data: Data, bookmark: Data, stem: String, suffix: String
  ) async throws -> URL {
    try Task.checkCancellation()
    var options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
    if AppEnvironment.sandboxed { options.insert(.withSecurityScope) }
    var stale = false
    let directory = try URL(
      resolvingBookmarkData: bookmark, options: options, relativeTo: nil,
      bookmarkDataIsStale: &stale)
    // Never silently follow a moved folder or refresh its authorization.
    guard !stale && directory.isFileURL else { throw CocoaError(.fileReadCorruptFile) }
    let accessed = directory.startAccessingSecurityScopedResource()
    defer { if accessed { directory.stopAccessingSecurityScopedResource() } }
    guard accessed || !AppEnvironment.sandboxed else { throw CocoaError(.fileWriteNoPermission) }
    try checkDirectory(directory)
    try Task.checkCancellation()
    return try await QuickImageWriter.write(data, in: directory, stem: stem, suffix: suffix)
  }
}
