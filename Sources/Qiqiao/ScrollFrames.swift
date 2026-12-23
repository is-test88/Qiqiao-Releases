import Darwin
import ScreenCaptureKit
import os

// Manual scrolling needs the frames between wheel events, even after a long idle period.
// Copy the pixels before returning the surface to ScreenCaptureKit's small rotating pool.
final class ScrollFrames: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
  typealias Sample = (image: CGImage, received: ContinuousClock.Instant)
  private let sink: AsyncThrowingStream<Sample, Error>.Continuation
  let samples: AsyncThrowingStream<Sample, Error>
  private let arrival = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
  var lastReceived: ContinuousClock.Instant? { arrival.withLock { $0 } }
  private let queue = DispatchQueue(label: "qiqiao.scroll.frames", qos: .userInitiated)

  init(width: Int, height: Int) {
    // Absorb brief scheduling stalls, but never retain an unbounded burst of Retina frames.
    let capacity = Self.capacity(width: width, height: height)
    (samples, sink) = AsyncThrowingStream.makeStream(bufferingPolicy: .bufferingNewest(capacity))
    super.init()
  }

  static func capacity(width: Int, height: Int) -> Int {
    // Keep intermediate frames through a brief MainActor stall on Retina displays.
    min(12, max(1, 96_000_000 / max(1, width * height * 4)))
  }

  @MainActor func start(filter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> SCStream {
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

  func receive(_ image: CGImage) {
    let now = ContinuousClock.now
    arrival.withLock { $0 = now }
    sink.yield((image, now))
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) {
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
    guard let image = Self.copyImage(buffer) else {
      sink.finish(throwing: StitchError.render)
      return
    }
    receive(image)
  }

  private static func copyImage(_ buffer: CVPixelBuffer) -> CGImage? {
    guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
      CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    guard let base = CVPixelBufferGetBaseAddress(buffer), height > 0, stride > 0,
      height <= Int.max / stride else { return nil }
    let space = CVImageBufferGetColorSpace(buffer)?.takeUnretainedValue() ?? CGColorSpaceCreateDeviceRGB()
    let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue |
      CGImageAlphaInfo.premultipliedFirst.rawValue)
    return try? ScrollPixels.make(width: width, height: height, stride: stride,
      space: space, info: info) { bytes in
      memcpy(bytes, base, stride * height)
    }
  }
}
