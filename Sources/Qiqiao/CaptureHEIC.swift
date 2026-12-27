import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// On large HEICs ImageIO leaves dirty allocator pages roughly proportional
/// to each output, even after the last image is released. Limit this cost to
/// one frame. The parent never transfers a source path or editable content.
enum CaptureHEIC {
  // Use a grid for HD and larger captures. Whole-frame ImageIO retains
  // dirty pages between consecutive copies even at desktop preview sizes.
  static let minimumPixels = 1_048_576
  private static let byteLimit = 256 * 1024 * 1024
  private static let magic: UInt64 = 0x5148_4549_4300_0001
  private static let footerSize = 3 * MemoryLayout<UInt64>.size

  // A short encoder can allocate and exit between external samples. Report
  // its own high water to the current operation only, without retaining images.
  @TaskLocal static var reportPeak: (@Sendable (UInt64) -> Void)?

  static func encode(_ fd: Int32, width: Int, height: Int, quality: Int,
                     binary: URL, name: String, write: (Data) throws -> Void) throws -> Bool {
    let worker = Process()
    worker.executableURL = binary
    worker.arguments = ["--capture-heic", String(width), String(height), String(quality)]
    worker.standardInput = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    worker.qualityOfService = .userInitiated
    try run(worker, width: width, height: height, name: name, write: write)
    return true
  }

  // Anonymous stdout avoids blocking either process on a full pipe. Keep the
  // encoded data private until the worker exits and the container is complete.
  static func run(_ worker: Process, width: Int, height: Int, name: String,
                  timeout: Duration = .seconds(125), write: (Data) throws -> Void) throws {
    let failure = ShelfImages.Failure.encoding(name)
    let done: Void? = try ImageWriteStream.withAnonymousFile { file in
      worker.standardOutput = file
      let stopped = DispatchSemaphore(value: 0)
      worker.terminationHandler = { _ in stopped.signal() }
      try Task.checkCancellation()
      let deadline = ContinuousClock.now.advanced(by: timeout)
      do { try worker.run() } catch { throw ShelfImages.Failure.heicUnavailable }
      defer {
        if worker.isRunning {
          worker.terminate()
          if stopped.wait(timeout: .now() + .milliseconds(200)) == .timedOut, worker.isRunning {
            kill(worker.processIdentifier, SIGKILL)
            _ = stopped.wait(timeout: .now() + .seconds(2))
          }
        }
      }
      while stopped.wait(timeout: .now() + .milliseconds(25)) == .timedOut {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw failure }
      }
      try Task.checkCancellation()
      guard worker.terminationReason == .exit, worker.terminationStatus == 0 else { throw failure }
      var info = stat()
      guard fstat(file.fileDescriptor, &info) == 0, info.st_nlink == 0,
        info.st_size > footerSize, info.st_size <= byteLimit + footerSize
      else { throw failure }
      let bytes = try ImageWriteStream.mappedData(file.fileDescriptor, size: Int(info.st_size))
      let size = bytes.count - footerSize
      let footer = bytes.suffix(footerSize).withUnsafeBytes { data in
        (0..<3).map { data.loadUnaligned(fromByteOffset: $0 * 8, as: UInt64.self).bigEndian }
      }
      guard footer[0] == magic, footer[1] == size else { throw failure }
      reportPeak?(footer[2])
      let image = bytes.prefix(size)
      guard let source = CGImageSourceCreateWithData(image as CFData, nil),
        CGImageSourceGetType(source) as String? == UTType.heic.identifier,
        ExportRasterAudit.hasOnlyPrimaryImage(image, source: source),
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        properties[kCGImagePropertyPixelWidth] as? Int == width,
        properties[kCGImagePropertyPixelHeight] as? Int == height else { throw failure }
      for offset in stride(from: 0, to: size, by: 65_536) {
        try Task.checkCancellation()
        try write(image.subdata(in: offset..<min(offset + 65_536, size)))
      }
      try Task.checkCancellation()
    }
    guard done != nil else { throw ShelfImages.Failure.heicUnavailable }
  }

  static func serve(_ args: [String]) -> Never {
    var info = stat(), output = stat()
    guard args.count == 4, Clip.launchedBySameExecutable,
      let width = Int(args[1]), let height = Int(args[2]), let quality = Int(args[3]),
      width > 0, height > 0, width <= 50_000_000 / height,
      width * height >= minimumPixels, (1...100).contains(quality),
      fstat(STDIN_FILENO, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 0,
      info.st_size == width * height * 3, fstat(STDOUT_FILENO, &output) == 0,
      output.st_mode & S_IFMT == S_IFREG, output.st_nlink == 0, output.st_size == 0
    else { exit(64) }
    signal(SIGALRM, SIG_DFL)
    alarm(120)
    do {
      let data = try ImageWriteStream.mappedData(STDIN_FILENO, size: Int(info.st_size))
      let sink = ImageWriteStream(.standardOutput, limit: UInt64(byteLimit))
      try CaptureHEICGrid(width: width, height: height).encode(data, quality: quality, into: sink)
      _ = try sink.verify(.standardOutput, anonymous: true)
      var usage = rusage_info_v4()
      let measured = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
          proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
        }
      }
      let peak = measured == 0 ? max(usage.ri_phys_footprint, usage.ri_lifetime_max_phys_footprint) : 0
      let footer = [magic, sink.count, peak].map(\.bigEndian).withUnsafeBytes { Data($0) }
      try FileHandle.standardOutput.write(contentsOf: footer)
      exit(0)
    } catch { exit(1) }
  }
}
