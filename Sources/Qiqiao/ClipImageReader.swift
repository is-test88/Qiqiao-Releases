import Darwin
import Foundation
import ImageIO
import os

// Vision retains its loaded models after the last request. Share one local
// reader during a burst and let the OS reclaim it afterwards. Only the two
// anonymous pipes carry data. No paths, clipboard names or text in arguments.
final class ClipImageReader: @unchecked Sendable {
  static let shared = ClipImageReader()
  // All mutable state and blocking I/O are confined to this queue.
  private let queue = DispatchQueue(label: "local.qiqiao.clip-image-reader", qos: .utility)
  private var session: Session?
  private var idle: DispatchWorkItem?
  private static let limit = 16 << 20

  // Explicit actions use the original image, without the history index's
  // normalization, tiling or text length cap. Only rasterized pixels cross
  // the pipe. In particular, no original under an editor mask is transmitted.
  enum Inspection: UInt8 {
    case text = 1, codes, shelf, redactions
    struct Result: Codable {
      var reading = ImageReading()
      var suggestions: [RedactionSuggestion] = []
    }

    // Run on ReadingWorker, never the UI thread. Avoid a second large
    // raster for posters, stitched captures or uncompressible photos.
    func perform(_ source: CGImage, marks: [Mark]? = nil) throws -> Result {
      func visible() throws -> CGImage {
        guard let marks else { return source }
        guard let image = Flatten.image(source, marks: marks) else { throw CocoaError(.fileReadTooLarge) }
        return image
      }
      guard let binary = QiqiaoApp.workerExecutable, source.height > 0,
        source.width <= 16_000_000 / source.height else { return try local(visible()) }
      let input: Input
      if let frame = InspectionFrame(source, marks: marks ?? []) {
        input = .pixels(frame, self)
      } else {
        let image = try visible()
        guard let data = try? Flatten.encodePNG(image), data.count <= limit else { return try local(image) }
        input = .image(data, self)
      }
      let reader = ClipImageReader.shared
      guard let bytes = try reader.queue.sync(execute: {
        try reader.exchange(input, binary: binary)
      }) else { return try local(visible()) }
      return try JSONDecoder().decode(Result.self, from: bytes)
    }

    fileprivate func local(_ image: CGImage) throws -> Result {
      switch self {
      case .text: Result(reading: ImageReading(text: try ImageReading.words(image, layout: .readable)))
      case .codes: Result(reading: ImageReading(codes: try ImageReading.payloads(image)))
      case .shelf: Result(reading: ImageReading.shelfReading(image))
      case .redactions: Result(suggestions: try EditorRedactionFinder.detect(in: image))
      }
    }
  }

  // A cancelled batch must not keep every remaining image alive while a
  // previous request runs Vision. Only the worker serving this particular
  // background request may be stopped. Other requests share the serial queue.
  struct ReadRequest: Sendable {
    private struct State {
      var bytes: Data?
      var waiter: CheckedContinuation<String?, Never>?
      var worker: Process?
    }
    private let state: OSAllocatedUnfairLock<State>
    init(_ data: Data) { state = OSAllocatedUnfairLock(initialState: State(bytes: data)) }

    func perform(on queue: DispatchQueue, read: @escaping @Sendable (Data) -> String?) async -> String? {
      await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          let pending = state.withLock { item in
            guard item.bytes != nil, item.waiter == nil else { return false } // Already started or cancelled.
            item.waiter = continuation
            return true
          }
          guard pending else { continuation.resume(returning: nil); return }
          queue.async {
            guard let data = state.withLock({ item in item.bytes }) else { return }
            let result = autoreleasepool { read(data) }
            take().waiter?.resume(returning: result)
          }
        }
      } onCancel: {
        let pending = take()
        pending.worker?.terminate()
        pending.waiter?.resume(returning: nil)
      }
    }
    private func take() -> State {
      state.withLock { item in
        defer { item = State() }
        return item
      }
    }
    // Registration happens after launch. Release the worker before it can be
    // reused, or retire the entire session if cancellation won the race.
    fileprivate func assign(_ worker: Process?) throws {
      try state.withLock { item in
        guard item.waiter != nil else { throw CancellationError() }
        item.worker = worker
      }
    }
  }

  func read(_ data: Data) async -> String? {
    guard !data.isEmpty, data.count <= Self.limit, !Task.isCancelled else { return nil }
    let request = ReadRequest(data)
    return await request.perform(on: queue) { [self] in recognize($0, request: request) }
  }

  private func recognize(_ data: Data, request: ReadRequest) -> String? {
    do {
      guard let binary = QiqiaoApp.workerExecutable,
        let bytes = try exchange(.history(data), binary: binary, request: request)
      else { return ClipImageTextIndex.recognize(data) }
      return bytes.isEmpty ? nil : String(data: bytes, encoding: .utf8)
    } catch { return nil }
  }

  private enum Input {
    case history(Data)
    case image(Data, Inspection)
    case pixels(InspectionFrame, Inspection)

    var foreground: Bool {
      if case .history = self { return false }
      return true
    }
  }

  // A nil reply permits the local fallback only when the reader could not
  // start. Do not automatically repeat a failed or timed-out recognition.
  private func exchange(_ input: Input, binary: URL, request: ReadRequest? = nil) throws -> Data? {
    dispatchPrecondition(condition: .onQueue(queue))
    idle?.cancel()
    if session == nil {
      session = try? Session(binary: binary, foreground: input.foreground)
    }
    guard let session else { return nil }
    do {
      try request?.assign(session.child)
      let reply = try session.read(input)
      try request?.assign(nil)
      let release = DispatchWorkItem { [weak self] in self?.session = nil }
      idle = release
      queue.asyncAfter(deadline: .now() + 1.5, execute: release)
      return reply
    } catch {
      self.session = nil
      throw error
    }
  }

  private final class Session {
    let child = Process()
    let input = Pipe()
    let output = Pipe()

    init(binary: URL, foreground: Bool) throws {
      child.executableURL = binary
      child.arguments = ["--history-image-reader"]
      child.standardInput = input
      child.standardOutput = output
      child.qualityOfService = foreground ? .userInitiated : .utility
      guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
        throw POSIXError(.EIO)
      }
      try child.run()
    }
    deinit {
      // EOF lets the idle reader exit without sending an application-level
      // quit request. The reader bounds its own lifetime if Vision stalls.
      try? input.fileHandleForWriting.close()
      try? output.fileHandleForReading.close()
    }

    func read(_ request: Input) throws -> Data {
      let pipe = input.fileHandleForWriting
      switch request {
      case .history(let data):
        try pipe.write(contentsOf: [UInt8(0)])
        try send(data, to: pipe)
      case .image(let data, let inspection):
        try pipe.write(contentsOf: [inspection.rawValue])
        try send(data, to: pipe)
      case .pixels(let frame, let inspection):
        try pipe.write(contentsOf: [inspection.rawValue | InspectionFrame.flag])
        try frame.write(to: pipe)
      }
      return try receive(from: output.fileHandleForReading)
    }
  }

  private static func send(_ bytes: Data, to output: FileHandle) throws {
    guard bytes.count <= limit else { throw POSIXError(.EMSGSIZE) }
    try withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { header in
      try output.write(contentsOf: header)
    }
    if !bytes.isEmpty { try output.write(contentsOf: bytes) }
  }

  private static func receive(from input: FileHandle) throws -> Data {
    func read(_ length: Int) throws -> Data {
      var result = Data()
      result.reserveCapacity(length)
      while result.count < length {
        guard let part = try input.read(upToCount: length - result.count), !part.isEmpty else {
          throw POSIXError(.EPIPE)
        }
        result.append(part)
      }
      return result
    }
    let count = try read(4).reduce(0) { ($0 << 8) | Int($1) }
    guard count <= limit else { throw POSIXError(.EMSGSIZE) }
    if count >= LargeImageBuffer.threshold { return try LargeImageBuffer.read(input, length: count) }
    return try read(count)
  }

  static func serve(_ arguments: [String]) -> Never {
    guard arguments.count == 1, Clip.launchedBySameExecutable,
      fcntl(STDOUT_FILENO, F_SETNOSIGPIPE, 1) == 0 else { exit(64) }
    // Only this dedicated process owns the alarm. A fresh deadline covers
    // the entire request, including a blocked pipe or model initialization.
    signal(SIGALRM, SIG_DFL)
    do {
      while true {
        alarm(120)
        try autoreleasepool {
          guard let mode = try FileHandle.standardInput.read(upToCount: 1)?.first
          else { throw POSIXError(.EPIPE) }
          if mode == 0 {
            let bytes = try receive(from: .standardInput)
            let result = ClipImageTextIndex.recognize(bytes) ?? ""
            try send(Data(result.utf8), to: .standardOutput)
          } else {
            guard let inspection = Inspection(rawValue: mode & ~InspectionFrame.flag) else { throw POSIXError(.EINVAL) }
            let image: CGImage
            if mode & InspectionFrame.flag != 0 {
              image = try InspectionFrame.read(from: .standardInput)
            } else {
              let bytes = try receive(from: .standardInput)
              guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil),
                decoded.height > 0, decoded.width <= 16_000_000 / decoded.height
              else { throw POSIXError(.EINVAL) }
              image = decoded
            }
            let reply = try JSONEncoder().encode(inspection.local(image))
            try send(reply, to: .standardOutput)
          }
        }
      }
    } catch { exit(0) }
  }
}
