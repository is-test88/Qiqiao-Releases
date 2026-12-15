import Darwin
import Foundation

struct BarLibrary {
  static let maxLayouts = 32
  static let maxBatch = 8
  private(set) var layouts = BarProfiles()
  private var previous: [BarProfiles] = []
  var canUndo: Bool { !previous.isEmpty }
  private(set) var revision = UUID()

  init(layouts: BarProfiles = BarProfiles()) { self.layouts = layouts }

  struct ClearRequest: Equatable {
    let profile: BarProfiles.Profile
    fileprivate let revision: UUID
  }

  enum ClearError: Error { case stale, verification }

  var pendingClear: ClearRequest? {
    guard let selected = layouts.selected, selected.rules.hasRules else { return nil }
    return ClearRequest(profile: selected, revision: revision)
  }

  // Capture the request before the modal dialogs. Even an edit followed by undo
  // invalidates the old confirmation. The backup path must be a new file.
  @discardableResult
  mutating func clear(_ request: ClearRequest, backup: URL?) throws -> Bool {
    guard let backup else { return false }
    guard pendingClear == request else { throw ClearError.stale }
    let rules = request.profile.rules
    let data = try rules.encoded()
    try Self.access(backup) {
      try Self.writeNew(data, to: backup)
      let decoded = try Self.readRules(at: backup, expected: data)
      guard decoded == rules else { throw ClearError.verification }
    }
    change { _ = $0.replaceSelected(with: BarRules()) }
    return true
  }

  mutating func change(_ edit: (inout BarProfiles) throws -> Void) rethrows {
    var next = layouts
    try edit(&next)
    guard next.profiles.count <= Self.maxLayouts,
      next.selected?.id != layouts.selected?.id || next.profiles != layouts.profiles
    else { return }
    if previous.count == 10 { previous.removeFirst() }
    previous.append(layouts)
    layouts = next
    revision = UUID()
  }

  var canEditSelection: Bool {
    layouts.selected != nil || layouts.profiles.count < Self.maxLayouts
  }

  // A menu can remain open through an edit followed by undo. Both the snapshot
  // and revision must match, and a rejected edit must not consume an undo slot.
  mutating func commit(_ updated: BarRules, replacing displayed: BarRules, revision expected: UUID) -> Bool {
    guard canEditSelection, expected == revision,
      (layouts.selected?.rules ?? BarRules()) == displayed, updated != displayed
    else { return false }
    change { _ = $0.replaceSelected(with: updated) }
    return revision != expected && layouts.selected?.rules == updated
  }

  mutating func undo() {
    if let last = previous.popLast() {
      layouts = last
      revision = UUID()
    }
  }

  mutating func load(_ urls: [URL]) throws {
    guard !urls.isEmpty, urls.count <= Self.maxBatch,
      urls.count <= Self.maxLayouts - layouts.profiles.count
    else { throw POSIXError(.E2BIG) }
    try change { next in
      for url in urls {
        let rules = try Self.access(url) { try Self.readRules(at: url) }
        next.add(name: url.deletingPathExtension().lastPathComponent, rules: rules)
      }
    }
  }

  static func save(_ rules: BarRules, to url: URL) throws {
    let data = try rules.encoded()
    try access(url) { try writeNew(data, to: url) }
  }

  private static func writeNew(_ data: Data, to url: URL) throws {
    // O_EXCL rejects any existing destination, including a dangling symbolic link.
    let fd = try openFile(url, flags: O_WRONLY | O_CREAT | O_EXCL)
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try handle.write(contentsOf: data)
    try handle.synchronize()
    try handle.close()
  }

  private static func access<T>(_ url: URL, body: () throws -> T) throws -> T {
    guard url.isFileURL, url.host == nil || url.host == "" || url.host?.lowercased() == "localhost",
      url.path.hasPrefix("/"), !url.path.utf8.contains(0),
      url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil
    else { throw CocoaError(.fileReadInvalidFileName) }
    let granted = url.startAccessingSecurityScopedResource()
    defer { if granted { url.stopAccessingSecurityScopedResource() } }
    return try body()
  }

  private static func openFile(_ url: URL, flags: Int32) throws -> Int32 {
    try url.withUnsafeFileSystemRepresentation { path in
      guard let path else { throw CocoaError(.fileReadInvalidFileName) }
      let fd = Darwin.open(path, flags | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
      guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      return fd
    }
  }

  private static func readRules(at url: URL, expected: Data? = nil) throws -> BarRules {
    var before = stat()
    guard
      url.withUnsafeFileSystemRepresentation({ path in
        guard let path else { return false }
        return lstat(path, &before) == 0
      }), before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1,
      before.st_size > 0, before.st_size <= BarRules.maxBytes
    else { throw CocoaError(.fileReadCorruptFile) }

    let fd = try openFile(url, flags: O_RDONLY)
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var actual = stat()
    guard fstat(fd, &actual) == 0, actual.st_dev == before.st_dev, actual.st_ino == before.st_ino,
      actual.st_nlink == 1, actual.st_mode & S_IFMT == S_IFREG, actual.st_size == before.st_size,
      let data = try handle.read(upToCount: BarRules.maxBytes + 1),
      data.count == actual.st_size
    else { throw CocoaError(.fileReadCorruptFile) }
    if let expected, data != expected { throw ClearError.verification }
    return try BarRules.decode(data)
  }
}
