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
  private static var binary: URL? {
    // Never relaunch the SwiftPM test runner or a host embedding the library.
    guard Bundle.main.bundleURL.pathExtension == "app",
      let executable = Bundle.main.executableURL, executable.lastPathComponent == "Qiqiao"
    else { return nil }
    return executable
  }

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
    func perform(_ image: CGImage) throws -> Result {
      guard let binary = ClipImageReader.binary, image.height > 0,
        image.width <= 16_000_000 / image.height,
        let data = try? Flatten.encodePNG(image), data.count <= limit
      else { return try local(image) }
      let reader = ClipImageReader.shared
      guard let bytes = try reader.queue.sync(execute: {
        try reader.exchange(data, binary: binary, inspection: self)
      }) else { return try local(image) }
      return try JSONDecoder().decode(Result.self, from: bytes)
    }

    fileprivate func local(_ image: CGImage) throws -> Result {
      switch self {
      case .text: Result(reading: ImageReading(text: try ImageReading.words(image)))
      case .codes: Result(reading: ImageReading(codes: try ImageReading.payloads(image)))
      case .shelf: Result(reading: ImageReading.shelfReading(image))
      case .redactions: Result(suggestions: try EditorRedactionFinder.detect(in: image))
      }
    }
  }

  func read(_ data: Data) async -> String? {
    guard !data.isEmpty, data.count <= Self.limit, !Task.isCancelled else { return nil }
    // Cancel queued work when a clip disappears while another image is in
    // Vision. An active request must still drain its reply to keep framing.
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        queue.async {
          guard !cancelled.withLock({ $0 }) else { continuation.resume(returning: nil); return }
          let result = autoreleasepool { self.recognize(data) }
          continuation.resume(returning: result)
        }
      }
    } onCancel: { cancelled.withLock { $0 = true } }
  }

  private func recognize(_ data: Data) -> String? {
    do {
      guard let binary = Self.binary, let bytes = try exchange(data, binary: binary, inspection: nil)
      else { return ClipImageTextIndex.recognize(data) }
      return bytes.isEmpty ? nil : String(data: bytes, encoding: .utf8)
    } catch { return nil }
  }

  // A nil reply permits the local fallback only when the reader could not
  // start. Do not automatically repeat a failed or timed-out recognition.
  private func exchange(_ data: Data, binary: URL, inspection: Inspection?) throws -> Data? {
    dispatchPrecondition(condition: .onQueue(queue))
    idle?.cancel()
    if session == nil {
      session = try? Session(binary: binary, foreground: inspection != nil)
    }
    guard let session else { return nil }
    do {
      let reply = try session.read(data, inspection: inspection)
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

    func read(_ data: Data, inspection: Inspection?) throws -> Data {
      try input.fileHandleForWriting.write(contentsOf: [inspection?.rawValue ?? 0])
      try send(data, to: input.fileHandleForWriting)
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
          let bytes = try receive(from: .standardInput)
          if mode == 0 {
            let result = ClipImageTextIndex.recognize(bytes) ?? ""
            try send(Data(result.utf8), to: .standardOutput)
          } else {
            guard let inspection = Inspection(rawValue: mode),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.height > 0, image.width <= 16_000_000 / image.height
            else { throw POSIXError(.EINVAL) }
            let reply = try JSONEncoder().encode(inspection.local(image))
            try send(reply, to: .standardOutput)
          }
        }
      }
    } catch { exit(0) }
  }
}
