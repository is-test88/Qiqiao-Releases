import AppKit

@MainActor final class EditorPreview: NSObject {
  static let shared = EditorPreview(
    directory: FileManager.default.temporaryDirectory
      .appendingPathComponent("Qiqiao-Preview-v1", isDirectory: true))
  private static let application = URL(
    fileURLWithPath: "/System/Applications/Preview.app", isDirectory: true)
  private let directory: URL
  private let lifetime: TimeInterval
  private var copies: [URL: Task<Void, Never>] = [:]
  private var closed = false

  init(directory: URL, lifetime: TimeInterval = 600) {
    self.directory = directory
    self.lifetime = lifetime
  }

  func start() {
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(terminated),
      name: NSWorkspace.didTerminateApplicationNotification, object: nil)
    recover()
  }

  @objc private func terminated(_ notification: Notification) {
    guard
      let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
      app.bundleURL?.standardizedFileURL.path == Self.application.path
    else { return }
    clear()
  }

  func close() {
    closed = true
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    clear()
  }

  private func clear() { for url in Array(copies.keys) { discard(url) } }

  private func discard(_ url: URL) {
    copies.removeValue(forKey: url)?.cancel()
    // Never recurse into a directory that replaced the temporary image.
    if Self.privateDirectory(directory) { _ = unlink(url.path) }
  }

  private func expire(_ url: URL, after seconds: TimeInterval) {
    copies[url]?.cancel()
    copies[url] = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
      self?.discard(url)
    }
  }

  nonisolated private static func privateDirectory(_ url: URL) -> Bool {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
      return false
    }
    return attrs[.type] as? FileAttributeType == .typeDirectory
      && attrs[.posixPermissions] as? Int == 0o700
      && attrs[.ownerAccountID] as? UInt32 == getuid()
  }

  // Recover only our own read-only UUID copies after an interrupted shutdown.
  func recover(now: Date = Date()) {
    guard Self.privateDirectory(directory),
      let files = try? FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: [.creationDateKey])
    else { return }
    for file in files where file.pathExtension == "png" {
      guard UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil,
        let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
        attrs[.type] as? FileAttributeType == .typeRegular,
        attrs[.posixPermissions] as? Int == 0o400,
        let created = attrs[.creationDate] as? Date
      else { continue }
      let left = lifetime - max(0, now.timeIntervalSince(created))
      if left <= 0 { discard(file) } else { expire(file, after: left) }
    }
  }

  private static func reserve(_ url: URL) throws -> FileHandle {
    let directory = url.deletingLastPathComponent()
    if !privateDirectory(directory) {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700])
    }
    guard privateDirectory(directory) else { throw CocoaError(.fileWriteNoPermission) }
    let fd = open(url.path, O_CREAT | O_WRONLY | O_EXCL | O_NOFOLLOW, 0o400)
    guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  }

  @concurrent private static func write(_ data: Data, to handle: FileHandle) async throws {
    let step = 1 << 20
    for start in stride(from: data.startIndex, to: data.endIndex, by: step) {
      try Task.checkCancellation()
      try handle.write(contentsOf: data[start..<min(start + step, data.endIndex)])
    }
    try handle.close()
  }

  func show(_ image: CGImage, marks: [Mark], style: EditorCanvasStyle = EditorCanvasStyle(),
            isScroll: Bool = false, submitting: () -> Void) async throws {
    try await handoff(image, marks: marks, style: style, isScroll: isScroll) { url in
      submitting()
      let options = NSWorkspace.OpenConfiguration()
      options.addsToRecentItems = false
      options.allowsRunningApplicationSubstitution = false
      options.promptsUserIfNeeded = false
      _ = try await NSWorkspace.shared.open(
        [url], withApplicationAt: Self.application,
        configuration: options)
    }
  }

  func handoff(_ image: CGImage, marks: [Mark], style: EditorCanvasStyle = EditorCanvasStyle(),
               isScroll: Bool = false, openCopy: (URL) async throws -> Void) async throws {
    try Task.checkCancellation()
    guard !closed else { throw CancellationError() }
    let bytes = try await EditorExport.encode(image, marks: marks, style: style, options: ShelfImages(),
                                              isScroll: isScroll, storage: .delivery)
    try Task.checkCancellation()
    guard !closed else { throw CancellationError() }
    let url = directory.appendingPathComponent(UUID().uuidString + ".png")
    // Register before yielding. Shutdown can unlink a pending file even while
    // the background writer still holds its descriptor.
    let handle = try Self.reserve(url)
    expire(url, after: lifetime)
    do {
      try await Self.write(bytes, to: handle)
      try Task.checkCancellation()
      guard !closed, copies[url] != nil else { throw CancellationError() }
      try await openCopy(url)
    } catch {
      discard(url)
      throw error
    }
  }
}
