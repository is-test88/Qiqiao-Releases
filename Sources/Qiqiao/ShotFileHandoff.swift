import AppKit
import Synchronization
import UniformTypeIdentifiers

/// A completed AppKit drag can still have outstanding file promises. Keep
/// the request alive independently of its panel, and let normal termination
/// drain accepted writes before the application cleans its private folders.
@MainActor enum ShotFileHandoff {
  // The drag's acknowledgement and the receiver's actual file writes have
  // separate lifetimes. AppKit can call the writer off-main after the drag
  // task has returned, so registration must not wait for a main-actor hop.
  nonisolated fileprivate static let activity = DispatchGroup()

  static var pending: Bool { activity.wait(timeout: .now()) == .timedOut }

  static func track(_ operation: @escaping @MainActor () async -> Void) {
    activity.enter()
    Task {
      defer { activity.leave() }
      await operation()
    }
  }

  static func drain() async {
    // Never block AppKit. A later write may have started between the group
    // becoming empty and this continuation returning to the main actor.
    while pending {
      await withCheckedContinuation { continuation in
        activity.notify(queue: .main) { continuation.resume() }
      }
    }
  }

  nonisolated static func publish(to url: URL, snapshot: () throws -> Data) throws {
    // Pin the receiver's chosen directory before any source I/O. Never
    // resolve a newly substituted parent after reading the screenshot.
    let destination = try ShotSaveDestination(url, replacingConfirmedFile: false)
    try destination.writeExclusiveVerified(snapshot())
  }
}

/// Never publish a capture's mutable, session-scoped URL. Finder and other
/// promise receivers choose their own durable destination. Smaller drags can
/// also be pasted directly by image-only destinations, without a file URL.
@MainActor final class ShotFileDrag {
  typealias Waiting = @MainActor (ShotFileDrag?) -> Void
  private static let maximumInlineBytes = 16 * 1024 * 1024
  private let events = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
  private var sources: [ShelfAccess] = []
  private var delegates: [ShotPromiseWriter] = []
  private var dragRecords: [NSPasteboardItem] = []
  private(set) var writers: [any NSPasteboardWriting] = []
  var hasPromises: Bool { !delegates.isEmpty }

  init(urls: [URL], accesses: [URL: ShelfAccess], inlineLimit: Int = maximumInlineBytes,
       requestTimeout: Duration = .seconds(30)) throws {
    // Offer inline PNGs for all selected captures or none. An image-only
    // receiver must not silently get a prefix of a large selection.
    var remaining = min(Self.maximumInlineBytes, max(0, inlineLimit))
    for url in urls {
      let access = accesses[url]
      if access?.owns(url) != true, ShelfLink.referencesPromise(url) {
        throw ShelfImages.Failure.sourceChanged
      }
      guard let input = access?.sealedShot else { continue }
      guard input.url == url, access?.owns(url) == true else { throw ShelfImages.Failure.sourceChanged }
      try input.verify()
      guard let count = input.byteCount, count > 0 else { throw ShelfImages.Failure.sourceChanged }
      remaining -= count
    }
    for (index, url) in urls.enumerated() {
      guard let access = accesses[url], let input = access.sealedShot else {
        writers.append(url as NSURL)
        continue
      }
      let name = urls.count > 1 ? String(format: "%03d-七巧截图.png", index + 1) : "七巧截图.png"
      let writer = ShotPromiseWriter(name: name, input: input,
        inlineLimit: remaining >= 0 ? input.byteCount ?? 0 : 0,
        requestTimeout: requestTimeout, signal: events.continuation)
      sources.append(access)
      delegates.append(writer)
      writers.append(ShotFileItem(writer))
    }
  }

  /// Only unclaimed files can be withdrawn. An image already read by the
  /// receiver and an active file write retain their real outcomes.
  func cancelWaiting() {
    for writer in delegates { writer.cancelOutstandingRequest() }
  }

  // AppKit adds the promised-file URL handshake for Finder only when the
  // NSDraggingItem's writer is itself an NSFilePromiseProvider. It also owns
  // the native provider's lazy callbacks, so register PNG explicitly on the
  // corresponding live record. Neither advertising a type nor the host
  // asking for a file name acknowledges receipt.
  func bindInlineImages(to board: NSPasteboard) {
    guard let records = board.pasteboardItems, records.count == writers.count,
      zip(records, writers).allSatisfy({ record, writer in
        guard let item = writer as? ShotFileItem else { return record.types.contains(.fileURL) }
        return !record.types.contains(.fileURL) && record.types.contains(.png) == item.offersPNG
      }) else { return }
    for (record, writer) in zip(records, writers) {
      guard let item = writer as? ShotFileItem, item.offersPNG else { continue }
      if record.setDataProvider(item, forTypes: [.png]) { dragRecords.append(record) }
    }
  }

  func finish(_ operation: NSDragOperation, timeout: Duration, waiting: Waiting? = nil,
              complete: @escaping @MainActor (NSDragOperation) -> Void) {
    if operation != .copy {
      for writer in delegates { writer.cancelIfWaiting() }
      // AppKit may reject the drop while a receiver's write callback is
      // already executing. Never let exit cleanup race that callback.
      guard delegates.contains(where: { $0.result == nil }) else {
        complete(operation)
        return
      }
    }
    // A name query is only a preview. Wait for a completed write or an
    // actual inline data request, never infer success from elapsed time.
    ShotFileHandoff.track { [self] in
      let timer = Task {
        do {
          try await Task.sleep(for: timeout)
          // Time out only unfulfilled representations. A different file may
          // take longer to write than the grace period for claiming a PNG.
          cancelWaiting()
        } catch {}
      }
      defer { timer.cancel(); events.continuation.finish() }
      var offeredCancellation = false
      events.continuation.yield()
      for await _ in events.stream {
        // The observer can cancel synchronously. Evaluate this event before
        // notifying it, then consume the cancellation event to hide the action.
        let results = delegates.compactMap(\.result)
        let finished = results.count == delegates.count
        if let waiting {
          let canCancel = !finished && delegates.contains { $0.awaitingReceiver }
          if offeredCancellation != canCancel {
            offeredCancellation = canCancel
            waiting(canCancel ? self : nil)
          }
        }
        guard finished else { continue }
        complete(results.allSatisfy { $0 } ? operation : [])
        return
      }
    }
  }
}

/// AppKit serializes extra types eagerly unless they are explicitly promised.
/// The standard file types and their destination remain entirely OS-managed.
private final class ShotNativePromise: NSFilePromiseProvider {
  override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
    super.writableTypes(for: pasteboard) + [.png]
  }

  override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard)
    -> NSPasteboard.WritingOptions {
    type == .png ? .promised : super.writingOptions(forType: type, pasteboard: pasteboard)
  }
}

/// A data provider for inline PNG requests. Also a writer for direct, non-drag
/// pasteboards, where there is no dragging session to bind the representation.
final class ShotFileItem: NSObject, NSPasteboardWriting, NSPasteboardItemDataProvider {
  let provider: NSFilePromiseProvider
  private let writer: ShotPromiseWriter
  var offersPNG: Bool { writer.inlineLimit > 0 }

  @MainActor fileprivate init(_ writer: ShotPromiseWriter) {
    self.writer = writer
    provider = writer.inlineLimit > 0
      ? ShotNativePromise(fileType: UTType.png.identifier, delegate: writer)
      : NSFilePromiseProvider(fileType: UTType.png.identifier, delegate: writer)
    // The native delegate is weak. The receiver may still hold the provider
    // after the drag's wrapper and the source panel have both gone away.
    provider.userInfo = writer
  }

  func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
    provider.writableTypes(for: pasteboard)
  }

  func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard)
    -> NSPasteboard.WritingOptions {
    if type == .png { return .promised }
    return provider.writingOptions(forType: type, pasteboard: pasteboard)
  }

  func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
    guard type == .png else { return provider.pasteboardPropertyList(forType: type) }
    guard let image = writer.imageData() else { return nil }
    writer.providedImage()
    return Clip.pasteboardBytes(image)
  }

  func pasteboard(_ board: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
    if type == .png {
      if let image = writer.imageData(), Clip.put(image, as: type, on: item) {
        writer.providedImage()
      }
    } else if let native = provider as? any NSPasteboardItemDataProvider {
      native.pasteboard(board, item: item, provideDataForType: type)
    } else if let value = provider.pasteboardPropertyList(forType: type) {
      item.setPropertyList(value, forType: type)
    }
  }
}

@MainActor private final class ShotPromiseWriter: NSObject, NSFilePromiseProviderDelegate {
  private enum Phase { case waiting, imageProvided, writing, finished(Bool) }
  // A single claim spans both queueing and writing. Its lifetime must not
  // leave a gap in which termination can tear down the temporary directory.
  private final class Claim: Sendable {
    init() { ShotFileHandoff.activity.enter() }
    deinit { ShotFileHandoff.activity.leave() }
  }
  private struct State {
    var phase = Phase.waiting
    var queued: Claim?
    // One immutable, verified, flattened PNG per *requested* representation.
    // It is owned only by this promise, never by a process-wide cache.
    var image: Data?
  }
  nonisolated private static let queue: OperationQueue = {
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 1
    queue.qualityOfService = .userInitiated
    return queue
  }()
  private let name: String
  private let input: ShelfImageInput
  private let requestTimeout: Duration
  private let state = Mutex(State())
  private let signal: AsyncStream<Void>.Continuation
  let inlineLimit: Int

  init(name: String, input: ShelfImageInput, inlineLimit: Int, requestTimeout: Duration,
       signal: AsyncStream<Void>.Continuation) {
    self.name = name
    self.input = input
    self.inlineLimit = inlineLimit
    self.requestTimeout = requestTimeout
    self.signal = signal
  }

  var result: Bool? {
    state.withLock { status in
      switch status.phase {
      case .finished(let success): return success
      case .imageProvided where status.queued == nil: return true
      default: return nil
      }
    }
  }

  nonisolated func imageData() -> Data? {
    // A destination can read PNG first, report .copy and then ask for the
    // file. The temporary shelf may no longer exist by the second request.
    guard inlineLimit > 0 else { return nil }
    let existing = state.withLock { status -> (cancelled: Bool, image: Data?) in
      if case .finished(false) = status.phase { return (true, nil) }
      return (false, status.image)
    }
    guard !existing.cancelled else { return nil }
    if let image = existing.image { return image }
    // Do not hold a lock during file I/O. A cancellation can race the read.
    guard let image = try? Self.png(input, limit: inlineLimit) else {
      cancelIfWaiting()
      return nil
    }
    return state.withLock { status in
      if case .finished(false) = status.phase { return nil }
      if let first = status.image { return first }
      status.image = image
      return image
    }
  }

  nonisolated func providedImage() {
    state.withLock { if case .waiting = $0.phase { $0.phase = .imageProvided } }
    signal.yield()
  }

  var awaitingReceiver: Bool {
    state.withLock { status in
      switch status.phase {
      case .waiting: true
      case .imageProvided: status.queued != nil
      case .writing, .finished: false
      }
    }
  }

  func cancelOutstandingRequest() { cancelIfWaiting(includingImage: false) }

  nonisolated func cancelIfWaiting(includingImage: Bool = true) {
    state.withLock { status in
      switch status.phase {
      case .waiting: break
      case .imageProvided: guard includingImage || status.queued != nil else { return }
      case .writing, .finished: return
      }
      status.phase = .finished(false)
      status.image = nil
      status.queued = nil
    }
    signal.yield()
  }

  nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider,
                                       fileNameForType fileType: String) -> String {
    name
  }

  // File Coordination calls this Objective-C delegate method from an XPC
  // queue, even for a drag initiated by a main-actor view.
  nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
    let registered = state.withLock { status -> Bool in
      guard status.queued == nil else { return false }
      switch status.phase {
      case .waiting, .imageProvided: status.queued = Claim(); return true
      case .writing, .finished: return false
      }
    }
    if registered {
      signal.yield()
      // A receiver may disappear after obtaining the queue. Do not keep the
      // provider, its image, or application termination alive indefinitely.
      Task.detached { [weak self, requestTimeout] in
        do { try await Task.sleep(for: requestTimeout) } catch { return }
        self?.cancelIfWaiting()
      }
    }
    return Self.queue
  }

  nonisolated static func png(_ input: ShelfImageInput, limit: Int) throws -> Data {
    let data = try input.verifiedData(maximumBytes: limit)
    guard data.starts(with: [0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10]) else {
      throw ShelfImages.Failure.input(input.url.lastPathComponent)
    }
    return data
  }

  nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                                      completionHandler: @escaping (Error?) -> Void) {
    // A cancellation or timeout may race a callback already queued by AppKit.
    // Once writing starts we always drain it, including the completion callback.
    let claim = state.withLock { state -> Claim? in
      switch state.phase {
      case .waiting, .imageProvided:
        let claim = state.queued ?? Claim()
        state.queued = nil
        state.phase = .writing
        return claim
      case .writing, .finished: return nil
      }
    }
    guard let claim else { completionHandler(CancellationError()); return }
    defer { withExtendedLifetime(claim) {} }
    signal.yield()
    let result = Result {
      let destination = try ShotSaveDestination(url, replacingConfirmedFile: false)
      if let image = state.withLock({ $0.image }) {
        // An earlier inline read fixed the exact bytes for this promise.
        try destination.writeExclusiveVerified(image)
      } else {
        try destination.writeExclusiveVerified(capture: input)
      }
    }
    switch result {
    case .success: completionHandler(nil)
    case .failure(let error): completionHandler(error)
    }
    let success = (try? result.get()) != nil
    state.withLock {
      $0.phase = .finished(success)
      if !success { $0.image = nil }
    }
    signal.yield()
  }
}
