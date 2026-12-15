import AppKit
import Synchronization

@MainActor enum ShelfPromiseReader {
  typealias Source =
    @MainActor (
      _ destination: URL, _ queue: OperationQueue,
      _ reader: @escaping @Sendable (URL, Error?) -> Void
    ) -> [String]

  enum Failure: LocalizedError {
    case invalid, duplicate, count, size, provider, timeout

    var errorDescription: String? {
      switch self {
      case .invalid: "拖入的文件与来源声明不一致，请重新拖入"
      case .duplicate: "拖入的文件重名，请分批拖入"
      case .count: "一次可接收 1 至 32 个文件"
      case .size: "单次拖入的文件合计不能超过 512 MiB"
      case .provider: "来源未能提供完整文件，请重新拖入"
      case .timeout: "等待文件超时，请重新拖入"
      }
    }
  }

  // AppKit requires calling in every promise synchronously during the actual drop.
  static func start(
    _ receivers: [NSFilePromiseReceiver], in directory: ShelfPromiseDirectory,
    progress: @escaping @MainActor @Sendable (Int) -> Void
  ) throws -> Task<[[URL]], Error> {
    guard (1...32).contains(receivers.count) else { throw Failure.count }
    let sources: [Source] = receivers.map { receiver in
      { destination, queue, reader in
        receiver.receivePromisedFiles(
          atDestination: destination, options: [:], operationQueue: queue, reader: reader)
        // Legacy senders may supply several files of one type. Only now are names available.
        return receiver.fileNames
      }
    }
    return try start(sources, in: directory, progress: progress)
  }

  private struct File: Sendable {
    let group: Int
    let url: URL
    let size: Int64
  }

  // A provider can finish before AppKit even returns the manifest. Serialize the
  // deadline decision with enqueue, not with later MainActor progress updates.
  private final class Delivery: Sendable {
    let deadline: ContinuousClock.Instant
    let now: @Sendable () -> ContinuousClock.Instant
    private let sink: Mutex<AsyncThrowingStream<File, Error>.Continuation>

    init(_ continuation: AsyncThrowingStream<File, Error>.Continuation, timeout: Duration,
         now: @escaping @Sendable () -> ContinuousClock.Instant) {
      self.now = now
      deadline = now().advanced(by: timeout)
      sink = Mutex(continuation)
    }

    func finish() { sink.withLock { $0.finish() } }

    func reader(for group: Int, in directory: ShelfPromiseDirectory)
      -> @Sendable (URL, Error?) -> Void
    {
      { [self] url, error in
        // Check even late files inside the coordinated callback for safe cleanup.
        // Never hold the stream lock across file I/O.
        let result = Result {
          guard error == nil else { throw Failure.provider }
          do {
            return File(group: group, url: url, size: try directory.check(url))
          } catch let failure as POSIXError where failure.code == .EFBIG {
            // The directory refuses one oversized file before the shared budget runs.
            // The refusal is not a LocalizedError, so it must become a reason here.
            throw Failure.size
          } catch is POSIXError {
            // A link, an alias or a replaced entry is not the promised regular file.
            throw Failure.invalid
          }
        }
        sink.withLock { continuation in
          guard now() < deadline else { return continuation.finish() }
          switch result {
          case .success(let file):
            if case .dropped = continuation.yield(file) {
              continuation.finish(throwing: Failure.count)
            }
          case .failure(let failure):
            continuation.finish(throwing: failure)
          }
        }
      }
    }
  }

  static func start(
    _ sources: [Source], in directory: ShelfPromiseDirectory, timeout: Duration = .seconds(90),
    now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
    progress: @escaping @MainActor @Sendable (Int) -> Void
  ) throws -> Task<[[URL]], Error> {
    guard (1...32).contains(sources.count) else { throw Failure.count }
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 1
    queue.qualityOfService = .userInitiated
    let (stream, sink) = AsyncThrowingStream<File, Error>.makeStream(
      bufferingPolicy: .bufferingOldest(32))
    let delivery = Delivery(sink, timeout: timeout, now: now)
    var registered = false
    defer { if !registered { delivery.finish() } }
    var groups = [[String]]()
    var seen = Set<String>()
    for (index, source) in sources.enumerated() {
      let names = source(directory.url, queue, delivery.reader(for: index, in: directory))
      guard !names.isEmpty, names.count <= 32 - seen.count else { throw Failure.count }
      for name in names {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
          !name.utf8.contains(0)
        else { throw Failure.invalid }
        guard seen.insert(name.lowercased()).inserted else { throw Failure.duplicate }
      }
      groups.append(names)
    }

    registered = true
    return Task {
      let timer = Task {
        try await Task.sleep(until: delivery.deadline, clock: .continuous)
        // Drain on-time callbacks first. Only an incomplete batch has timed out.
        delivery.finish()
      }
      defer {
        timer.cancel()
        delivery.finish()
        withExtendedLifetime((sources, queue)) {}
      }
      var files = [String: URL]()
      var remaining: Int64 = 512 * 1024 * 1024
      for try await file in stream {
        try Task.checkCancellation()
        let name = file.url.lastPathComponent
        guard groups[file.group].contains(name) else { throw Failure.invalid }
        guard files[name] == nil else { throw Failure.duplicate }
        guard (0...remaining).contains(file.size) else { throw Failure.size }
        remaining -= file.size
        files[name] = file.url
        progress(files.count)
        try Task.checkCancellation()
        // Drain already buffered errors and duplicates before returning a complete batch.
        if files.count == seen.count { delivery.finish() }
      }
      try Task.checkCancellation()
      guard files.count == seen.count else { throw Failure.timeout }
      return try groups.map { group in
        try group.map { name in
          guard let url = files[name] else { throw Failure.invalid }
          return url
        }
      }
    }
  }
}
