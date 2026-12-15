import Darwin
import Foundation

struct WatchItem: Sendable {
  let url: URL
  let stamp: WatchStamp
}

// A single buffered wakeup suffices: every pass reconciles the whole directory.
// The descriptor belongs solely to the dispatch source after initialization.
private final class DirectoryEvents: @unchecked Sendable {
  private let folderID: String
  private let source: DispatchSourceFileSystemObject
  private let channel = AsyncThrowingStream<Void, Error>.makeStream(
    bufferingPolicy: .bufferingNewest(1))
  var events: AsyncThrowingStream<Void, Error> { channel.stream }

  init(_ folder: URL) throws {
    guard folder.isFileURL, !folder.path.utf8.contains(0),
      folder.host?.isEmpty != false || folder.host?.lowercased() == "localhost"
    else { throw CocoaError(.fileReadUnsupportedScheme) }
    let fd = open(folder.path, O_EVTONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    var info = stat()
    guard fstat(fd, &info) == 0 else {
      let code = errno
      close(fd)
      throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
    folderID = WatchScan.folderID(info)
    let invalid: DispatchSource.FileSystemEvent = [.rename, .delete, .revoke]
    source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd, eventMask: invalid.union([.write, .extend, .attrib, .link]),
      queue: .global(qos: .utility))
    source.setCancelHandler { close(fd) }
    // Do not take a baseline before the kernel has attached the listener.
    source.setRegistrationHandler { [weak self] in self?.wake() }
    source.setEventHandler { [weak self] in
      guard let self else { return }
      if source.data.isDisjoint(with: invalid) {
        wake()
      } else {
        channel.continuation.finish(throwing: CocoaError(.fileReadNoSuchFile))
        source.cancel()
      }
    }
    source.activate()
  }

  func verify(_ folder: URL, scan: WatchScan) throws {
    try Task.checkCancellation()
    var info = stat()
    guard !source.isCancelled, scan.folderID == folderID, lstat(folder.path, &info) == 0,
      info.st_mode & S_IFMT == S_IFDIR, WatchScan.folderID(info) == folderID
    else { throw CocoaError(.fileReadNoSuchFile) }
  }

  func wake() { channel.continuation.yield(()) }

  func stop() {
    source.cancel()
    channel.continuation.finish()
  }
}

enum WatchStream {
  @concurrent static func run(
    folder: URL, filter: WatchFilter, keyword: String,
    receive: @escaping @MainActor @Sendable ([WatchItem]) async -> Bool
  ) async throws {
    try Task.checkCancellation()
    let listener = try DirectoryEvents(folder)
    defer { listener.stop() }
    try await withTaskCancellationHandler {
      var consumed = Set<String>()
      var pending = [URL: WatchStamp]()
      var baseline = false
      var emptySince = [String: ContinuousClock.Instant]()
      for try await _ in listener.events {
        try Task.checkCancellation()
        let scan = try WatchScan.read(folder, filter: filter, keyword: keyword)
        try listener.verify(folder, scan: scan)
        if !baseline {
          baseline = true
          consumed = Set(scan.files.values.map(\.identity))
          while !(await receive([])) {
            try await Task.sleep(for: .milliseconds(650))
            try listener.verify(folder, scan: scan)
          }
          continue
        }
        // Keep identities through renames and hard links, but bound history in long-running sessions.
        if consumed.count > 20_000 { consumed.formIntersection(scan.files.values.map(\.identity)) }
        var next = [URL: WatchStamp]()
        var ready = [WatchItem]()
        var seen = Set<String>()
        var empty = [String: ContinuousClock.Instant]()
        let now = ContinuousClock.now
        let candidates = scan.files.filter { !consumed.contains($0.value.identity) }
        for (url, stamp) in candidates.sorted(by: { $0.key.path < $1.key.path }) {
          guard seen.insert(stamp.identity).inserted else { continue }
          if stamp.size == 0 {
            // An empty placeholder must not keep a directory polling forever.
            let first = emptySince[stamp.identity] ?? now
            empty[stamp.identity] = first
            if first.duration(to: now) < .seconds(5) { next[url] = stamp }
            continue
          }
          next[url] = stamp
          if pending[url] == stamp { ready.append(WatchItem(url: url, stamp: stamp)) }
        }
        emptySince = empty
        for offset in stride(from: 0, to: ready.count, by: 32) {
          try Task.checkCancellation()
          let batch = ready[offset...].prefix(32).filter { $0.stamp.matches($0.url) }
          guard !batch.isEmpty else { continue }
          try listener.verify(folder, scan: scan)
          guard await receive(batch) else { break }
          for item in batch {
            consumed.insert(item.stamp.identity)
            next.removeValue(forKey: item.url)
          }
        }
        pending = next
        if !pending.isEmpty {
          // Only rescan while there is unfinished work. Writes inside a new file need not
          // generate another directory event, and retries must check the stamp again.
          try await Task.sleep(for: .milliseconds(650))
          listener.wake()
        }
      }
      try Task.checkCancellation()
    } onCancel: {
      listener.stop()
    }
  }
}
