import Darwin
import Foundation

/// The caller holds the original folder grant through the operation and undo.
struct ShelfTrash: Sendable {
  enum Failure: LocalizedError, Equatable {
    case alreadyTrashed, committed

    var errorDescription: String? {
      switch self {
      case .alreadyTrashed: "该文件已在废纸篓中，请在访达中确认。"
      case .committed: "移动已执行，但无法验证文件位置。请检查访达中的废纸篓和原文件夹，避免重复操作。"
      }
    }
  }

  struct Receipt: Sendable {
    let source: URL
    let trashed: URL
    fileprivate let parent: ShelfRelocation.Directory
    fileprivate let revision: ShelfRelocation

    func matchesRestored(_ url: URL) -> Bool {
      revision.matchesMovedFile(url)
    }

    func restore() throws {
      do {
        try revision.move(to: source, directory: parent)
      } catch ShelfRelocation.Failure.committed {
        throw Failure.committed
      }
    }
  }

  let source: URL
  private let revision: ShelfRelocation

  init(_ source: URL) throws {
    revision = try ShelfRelocation(source)
    try Self.checkLocation(source)
    self.source = source
  }

  private static func checkLocation(_ url: URL) throws {
    let components = url.deletingLastPathComponent().pathComponents
    guard !components.contains(where: { [".trash", ".trashes"].contains($0.lowercased()) })
    else { throw Failure.alreadyTrashed }
  }

  static func systemTrash(_ url: URL) throws -> URL {
    var relationship = FileManager.URLRelationship.other
    if (try? FileManager.default.getRelationship(
      &relationship, of: .trashDirectory, in: .userDomainMask, toItemAt: url)) != nil,
      relationship != .other
    { throw Failure.alreadyTrashed }
    var location: NSURL?
    try FileManager.default.trashItem(at: url, resultingItemURL: &location)
    guard let location else { throw Failure.committed }
    return location as URL
  }

  func perform(using trash: @Sendable (URL) throws -> URL = Self.systemTrash) throws -> Receipt {
    let parent = try revision.checkedParent()
    try Task.checkCancellation()
    let location = try trash(source)
    // The system may rename a collision. Only its returned URL can identify
    // the destination. A failed verification must never trigger another move.
    do {
      var info = stat()
      guard lstat(source.path, &info) == -1, errno == ENOENT else { throw Failure.committed }
      let moved = try ShelfRelocation(location)
      _ = try moved.checkedParent()
      guard revision.matchesMovedRevision(moved) else { throw Failure.committed }
      return Receipt(source: source, trashed: location, parent: parent, revision: moved)
    } catch {
      throw Failure.committed
    }
  }
}
