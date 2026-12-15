import Foundation

// A system Vision call can outlive the user's request during first-use model preparation.
// Keep one serial worker and let the UI stop waiting without joining that synchronous call.
enum ReadingWorker {
  enum Failure: Error { case timedOut }
  private static let queue = DispatchQueue(label: "local.qiqiao.reading", qos: .userInitiated)
  static func run<T: Sendable>(
    timeout: Duration = .seconds(120), work: @escaping @Sendable () throws -> T
  ) async throws -> T {
    try Task.checkCancellation()
    let (stream, sink) = AsyncThrowingStream<T, Error>.makeStream(
      bufferingPolicy: .bufferingOldest(1))
    let deadline = ContinuousClock.now.advanced(by: timeout)
    let timer = Task {
      do {
        try await Task.sleep(until: deadline, clock: .continuous)
        sink.finish(throwing: Failure.timedOut)
      } catch {}
    }
    let item = DispatchWorkItem {
      do {
        guard ContinuousClock.now < deadline else { throw Failure.timedOut }
        let value = try autoreleasepool(invoking: work)
        guard ContinuousClock.now < deadline else { throw Failure.timedOut }
        sink.yield(value)
        sink.finish()
      } catch { sink.finish(throwing: error) }
    }
    queue.async(execute: item)
    defer {
      timer.cancel()
      item.cancel()
      sink.finish()
    }
    var iterator = stream.makeAsyncIterator()
    guard let value = try await iterator.next() else { throw CancellationError() }
    try Task.checkCancellation()
    return value
  }
}
