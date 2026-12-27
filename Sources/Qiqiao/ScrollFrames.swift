import Darwin
import ScreenCaptureKit
import os

// Manual scrolling needs the frames between wheel events, even after a long idle period.
// Copy the pixels before returning the surface to ScreenCaptureKit's small rotating pool.
final class ScrollFrames: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
  enum Interruption: Error { case overflow, permission }
  final class Sample: Sendable {
    let image: ScrollArchive
    let received: ContinuousClock.Instant
    let checkedAtSource: Bool
    let source: ScrollTarget?
    init(_ image: ScrollArchive, checkedAtSource: Bool, source: ScrollTarget?) {
      self.image = image
      self.received = .now
      self.checkedAtSource = checkedAtSource
      self.source = source
    }
  }
  private struct Arrival {
    var time: ContinuousClock.Instant?
    weak var pending: Sample?
  }
  private let sink: AsyncThrowingStream<Sample, Error>.Continuation
  let samples: AsyncThrowingStream<Sample, Error>
  private let arrival = OSAllocatedUnfairLock(initialState: Arrival())
  var lastReceived: ContinuousClock.Instant? { arrival.withLock { $0.time } }
  private let queue = DispatchQueue(label: "qiqiao.scroll.frames", qos: .userInitiated)
  private let filteredWindow: ScrollTarget?

  convenience init(width: Int, height: Int) {
    self.init(width: width, height: height, filteredWindow: nil)
  }

  private init(width: Int, height: Int, filteredWindow: ScrollTarget?) {
    self.filteredWindow = filteredWindow
    // Absorb brief scheduling stalls, but never retain an unbounded burst of Retina frames.
    let capacity = Self.capacity(width: width, height: height)
    // A later frame can look identical to the last committed viewport even
    // though a complete excursion to the end of the page has been lost.
    // Keep a contiguous prefix and stop at the first missing sample.
    (samples, sink) = AsyncThrowingStream.makeStream(bufferingPolicy: .bufferingOldest(capacity))
    super.init()
  }

  static func capacity(width: Int, height: Int) -> Int {
    // Keep intermediate frames through a brief MainActor stall on Retina displays.
    min(12, max(1, 96_000_000 / max(1, width * height * 4)))
  }

  // The consumer may be several frames behind the window server. A fresh
  // hit test there cannot identify a frame queued during a brief switch, or
  // an unrelated window overlapping just the edge of the selected area.
  @MainActor static func capture(_ target: ScrollTarget, display: SCDisplay, windows: [SCWindow],
                                 configuration: SCStreamConfiguration) async throws -> (ScrollFrames, SCStream) {
    let area = configuration.sourceRect.offsetBy(dx: display.frame.minX, dy: display.frame.minY)
    let candidates = windows.filter { $0.windowID == target.window }
    func matches(_ window: SCWindow) -> Bool {
      window.windowID == target.window && window.owningApplication?.processID == target.pid
        && window.frame == target.bounds && window.windowLayer == 0 && window.isOnScreen
    }
    guard !area.isEmpty, display.frame.contains(area), target.bounds.contains(area),
      candidates.count == 1, let window = candidates.first, matches(window) else { throw ShotError.windowChanged }
    let filter = SCContentFilter(display: display, including: [window])
    filter.includeMenuBar = false
    if #available(macOS 15.2, *) {
      let included = filter.includedWindows
      guard included.count == 1, let only = included.first, matches(only) else { throw ShotError.windowChanged }
    }
    configuration.includeChildWindows = false
    configuration.ignoreShadowsDisplay = true
    configuration.shouldBeOpaque = true
    let feed = ScrollFrames(width: configuration.width, height: configuration.height, filteredWindow: target)
    try Task.checkCancellation()
    let stream = try await feed.start(filter: filter, configuration: configuration)
    return (feed, stream)
  }

  @MainActor private func start(filter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> SCStream {
    configuration.minimumFrameInterval = CMTime.zero
    configuration.queueDepth = 6
    configuration.capturesAudio = false
    let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
    try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    try await stream.startCapture()
    return stream
  }

  func stop(_ stream: SCStream) {
    sink.finish()
    stream.stopCapture { _ in }
  }

  // Close on the producer queue, behind any frame that is still being
  // copied. Finishing (instead of cancelling) lets the consumer drain the
  // bounded stream, including the frame already inside the matcher.
  func finishAfterPendingFrames() {
    queue.async { [sink] in sink.finish() }
  }

  // The matcher can be ahead of a copy already running on this queue.
  // Use the actual sample identity at the producer boundary. A timestamp
  // comparison on the main actor alone cannot exclude another arrival.
  @discardableResult
  func finishIfLatest(_ matched: Sample) async -> Bool {
    await withCheckedContinuation { reply in
      queue.async { [self] in
        let current = arrival.withLock { $0.pending === matched }
        if current { sink.finish() }
        reply.resume(returning: current)
      }
    }
  }

  func receive(_ image: CGImage, from source: ScrollTarget? = nil) {
    enqueue(ScrollArchive(image, compress: false), checkedAtSource: false, source: source)
  }

  func receive(_ image: ScrollArchive) {
    enqueue(image, checkedAtSource: false, source: nil)
  }

  private func enqueue(_ image: ScrollArchive, checkedAtSource: Bool, source: ScrollTarget?) {
    // A display refresh can deliver several identical frames per wheel
    // pulse. Only fold a consecutive exact repeat still held by the stream
    // or its matcher. Never pin a frame after consumption, fold a return
    // to an earlier viewport, or omit a source/permission transition.
    if let pending = arrival.withLock({ $0.pending }),
      pending.checkedAtSource == checkedAtSource, pending.source == source,
      image.matchesPackedFrame(pending.image) { return }
    let sample = Sample(image, checkedAtSource: checkedAtSource, source: source)
    switch sink.yield(sample) {
    case .enqueued: arrival.withLock { $0 = Arrival(time: sample.received, pending: sample) }
    case .terminated: break
    case .dropped: sink.finish(throwing: Interruption.overflow)
    @unknown default: sink.finish(throwing: Interruption.overflow)
    }
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    fail(error)
  }

  func fail(_ error: Error) {
    sink.finish(throwing: error)
  }

  func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
    of type: SCStreamOutputType) {
    guard type == .screen, sampleBuffer.isValid,
      let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer,
        createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
      let status = attachments.first?[.status] as? Int,
      status == SCFrameStatus.complete.rawValue,
      let buffer = sampleBuffer.imageBuffer else { return }
    // Check before reading the rotating surface on the serial producer queue.
    // The consumer independently checks again after matching, before commit.
    guard CGPreflightScreenCaptureAccess() else {
      fail(Interruption.permission)
      return
    }
    guard let image = Self.copyImage(buffer) else {
      fail(StitchError.render)
      return
    }
    enqueue(image, checkedAtSource: true, source: filteredWindow)
  }

  static func copyImage(_ buffer: CVPixelBuffer) -> ScrollArchive? {
    guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
      CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    guard let base = CVPixelBufferGetBaseAddress(buffer), height > 0, stride > 0,
      height <= Int.max / stride else { return nil }
    let space = CVImageBufferGetColorSpace(buffer)?.takeUnretainedValue() ?? CGColorSpaceCreateDeviceRGB()
    return try? ScrollArchive(bgra: UnsafeRawBufferPointer(start: base, count: stride * height),
      width: width, height: height, rowBytes: stride, space: space)
  }
}
