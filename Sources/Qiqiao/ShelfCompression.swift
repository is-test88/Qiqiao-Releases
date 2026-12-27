import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Compress verified, upright PNGs without building an ImageIO source.
/// Only freshly rendered sRGB pixels reach the destination.
struct ShelfCompression {
  private let source: PNGStripSource
  private let width: Int
  private let height: Int
  private let name: String
  private var originalSize: Bool { source.width == width && source.height == height }

  init?(_ input: ShelfImageInput, edge: Int?, rgbCapture: Bool = false) throws {
    guard let source = try PNGStripSource(input) ?? (rgbCapture ? PNGStripSource(rgbCapture: input) : nil)
    else { return nil }
    self.source = source
    name = input.url.lastPathComponent
    if let edge, edge < max(source.width, source.height) {
      guard let size = PNGStripThumbnail.dimensions(source, edge: edge) else { return nil }
      width = size.width
      height = size.height
    } else {
      width = source.width
      height = source.height
    }
  }

  func png(write: @escaping (Data) throws -> Void) throws -> Bool {
    // An ancillary chunk *after* IDAT can require a color/orientation-aware
    // fallback. Decide that before handing the first byte to a non-seekable
    // sink. The second pass is pinned to the very same file revision.
    do {
      try source.readRows(convertedTo: .sRGB) { _ in }
    } catch PNGStripSource.Failure.unsupported {
      return false
    } catch PNGStripSource.Failure.corrupt {
      throw ShelfImages.Failure.input(name)
    }
    let writer = try PNGScanlines(width: width, height: height, write: write)
    if originalSize {
      try source.readRows(convertedTo: .sRGB) {
        try writer.append($0, rowBytes: $0.count, rows: 1, premultiplied: false)
      }
    } else {
      // Average in premultiplied space so transparent pixels contribute
      // neither a dark fringe nor hidden RGB to a visible neighbor.
      try PNGStripThumbnail.rows(source, width: width, height: height, transparent: true, profile: .sRGB) {
        try writer.append($0, rowBytes: $0.count, rows: 1)
      }
    }
    try writer.finish()
    return true
  }

  private func rgbRows(_ emit: (UnsafeRawBufferPointer) throws -> Void) throws {
    guard originalSize else {
      return try PNGStripThumbnail.rows(source, width: width, height: height, transparent: false,
                                        profile: .sRGB, emit: emit)
    }
    let rgb = UnsafeMutableRawBufferPointer.allocate(byteCount: width * 3, alignment: 16)
    defer { rgb.deallocate() }
    try source.readRows(convertedTo: .sRGB) { row in
      for x in 0..<width {
        let a = row[4 * x + 3]
        if a == 255 {
          rgb[3 * x] = row[4 * x]
          rgb[3 * x + 1] = row[4 * x + 1]
          rgb[3 * x + 2] = row[4 * x + 2]
        } else {
          for c in 0..<3 { rgb[3 * x + c] = PNGStripSource.overWhite(row[4 * x + c], alpha: a) }
        }
      }
      try emit(UnsafeRawBufferPointer(rgb))
    }
  }

  private func stage(_ stream: ImageWriteStream) throws {
    try rgbRows { bytes in
      guard stream.put(bytes) == bytes.count else { throw CocoaError(.fileWriteUnknown) }
    }
  }

  // The normal converter never writes its input to disk. Only a previously
  // staged, flattened capture may hand its anonymous RGB scratch to a worker.
  func isolatedHEIC(quality: Int, write: @escaping (Data) throws -> Void) throws -> Bool {
    guard width * height >= CaptureHEIC.minimumPixels else { return false }
    guard let binary = QiqiaoApp.workerExecutable else { throw ShelfImages.Failure.heicUnavailable }
    let count = width * height * 3
    var prepared = false
    do {
      let result = try ImageWriteStream.withScratch(limit: count, stage) { fd, size in
        guard size == count else { throw ShelfImages.Failure.encoding(name) }
        prepared = true
        return try CaptureHEIC.encode(fd, width: width, height: height, quality: quality,
                                      binary: binary, name: name, write: write)
      }
      guard let result else { throw ShelfImages.Failure.heicUnavailable }
      return result
    } catch PNGStripSource.Failure.unsupported where !prepared {
      throw ShelfImages.Failure.input(name)
    } catch PNGStripSource.Failure.corrupt where !prepared {
      throw ShelfImages.Failure.input(name)
    }
  }

  static func raster(_ data: Data, width: Int, height: Int, name: String) throws -> CGImage {
    guard data.count == width * height * 3, let space = CGColorSpace(name: CGColorSpace.sRGB)
    else { throw ShelfImages.Failure.encoding(name) }
    let owner = data as NSData
    let retained = Unmanaged.passRetained(owner)
    guard let provider = CGDataProvider(dataInfo: retained.toOpaque(), data: owner.bytes, size: data.count,
      releaseData: { info, _, _ in
        if let info { Unmanaged<NSData>.fromOpaque(info).release() }
      }) else {
      retained.release()
      throw ShelfImages.Failure.encoding(name)
    }
    guard let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24,
      bytesPerRow: width * 3, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { throw ShelfImages.Failure.encoding(name) }
    return image
  }

  func rgb(capture: Bool, scratchBudget: UInt64 = .max) throws -> CGImage? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw ShelfImages.Failure.encoding(name) }
    do {
      // Only an already staged capture can use the anonymous scratch file.
      // Never map the input, or spill files from the general image converter.
      let count = width * height * 3
      if capture, count >= 2 * 1024 * 1024,
        let data = try ImageWriteStream.optionalScratch(budget: min(UInt64(count), scratchBudget), { stream in
          // No output has been sent to the caller. A short scratch write
          // can safely restart here, with the original revision checks.
          try rgbRows(stream.appendToScratch)
          return try stream.mappedSnapshot(allowingSave: false)
        }) {
        return try Self.raster(data, width: width, height: height, name: name)
      }
      return try LargeImageBuffer.rgb(width: width, height: height, alpha: .none, space: space) { pixels, stride in
        var y = 0
        try rgbRows { line in
          (pixels + y * stride).copyMemory(from: line.baseAddress!, byteCount: line.count)
          y += 1
        }
      }
    } catch PNGStripSource.Failure.unsupported {
      return nil
    } catch PNGStripSource.Failure.corrupt {
      throw ShelfImages.Failure.input(name)
    }
  }
}

/// ImageIO may deliver the whole encoded file in one callback. Bound the
/// owned copy passed to clients, and preserve the first write failure.
final class ShelfCompressionSink {
  private let write: (Data) throws -> Void
  private var failure: Error?
  private var written = 0

  init(_ write: @escaping (Data) throws -> Void) { self.write = write }

  private func put(_ bytes: UnsafeRawPointer, count: Int) -> Int {
    guard failure == nil else { return 0 }
    do {
      var done = 0
      while done < count {
        try Task.checkCancellation()
        let n = min(65_536, count - done)
        try write(Data(bytes: bytes + done, count: n))
        done += n
      }
      written += done
      return done
    } catch {
      failure = error
      return 0
    }
  }

  func encode(_ image: CGImage, options: ShelfImages, name: String) throws {
    try Task.checkCancellation()
    var settings: [CFString: Any] = [kCGImageDestinationEmbedThumbnail: false]
    if options.format != .png { settings[kCGImageDestinationLossyCompressionQuality] = Double(options.quality) / 100 }
    if options.format == .jpeg, let encoded = try JPEGWorkspace.bands(image, settings: settings as CFDictionary) {
      let consumed = encoded.withUnsafeBytes { put($0.baseAddress!, count: $0.count) }
      if let failure { throw failure }
      guard consumed == encoded.count else { throw ShelfImages.Failure.encoding(name) }
      return
    }
    if options.format == .jpeg, let data = JPEGWorkspace.makeData(),
      let destination = CGImageDestinationCreateWithData(data, options.format.type.identifier as CFString, 1, nil) {
      CGImageDestinationAddImage(destination, image, settings as CFDictionary)
      guard CGImageDestinationFinalize(destination), let bytes = CFDataGetBytePtr(data),
        CFDataGetLength(data) > 0 else { throw ShelfImages.Failure.encoding(name) }
      let count = CFDataGetLength(data)
      let consumed = withExtendedLifetime(data) { put(bytes, count: count) }
      if let failure { throw failure }
      guard consumed == count else { throw ShelfImages.Failure.encoding(name) }
      return
    }
    var callbacks = CGDataConsumerCallbacks(putBytes: { info, bytes, count in
      guard let info else { return 0 }
      return Unmanaged<ShelfCompressionSink>.fromOpaque(info).takeUnretainedValue().put(bytes, count: count)
    }, releaseConsumer: { info in
      if let info { Unmanaged<ShelfCompressionSink>.fromOpaque(info).release() }
    })
    let owner = Unmanaged.passRetained(self)
    guard let consumer = CGDataConsumer(info: owner.toOpaque(), cbks: &callbacks) else {
      owner.release()
      throw ShelfImages.Failure.encoding(name)
    }
    guard let destination = CGImageDestinationCreateWithDataConsumer(
      consumer, options.format.type.identifier as CFString, 1, nil)
    else { throw ShelfImages.Failure.encoding(name) }
    CGImageDestinationAddImage(destination, image, settings as CFDictionary)
    let ok = CGImageDestinationFinalize(destination)
    if let failure { throw failure }
    guard ok, written > 0 else { throw ShelfImages.Failure.encoding(name) }
  }
}
