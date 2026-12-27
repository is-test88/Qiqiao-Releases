import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ShelfComposition: Sendable {
  enum Output: String, CaseIterable, Sendable {
    case pdf = "PDF"
    case collage = "拼图"
  }
  enum Paper: String, CaseIterable, Sendable {
    case natural = "随图片"
    case a4 = "A4"
    case letter = "Letter"
    func page(for size: CGSize) -> CGSize {
      if self == .natural {
        let scale = min(1, 14400 / max(size.width, size.height))
        return CGSize(width: min(14400, max(1, size.width * scale)),
                      height: min(14400, max(1, size.height * scale)))
      }
      let short: CGFloat = self == .a4 ? 595.28 : 612
      let long: CGFloat = self == .a4 ? 841.89 : 792
      return size.width > size.height
        ? CGSize(width: long, height: short) : CGSize(width: short, height: long)
    }
  }
  enum Layout: String, CaseIterable, Sendable {
    case vertical = "竖拼"
    case horizontal = "横拼"
    case grid = "网格"
  }
  enum Failure: Error { case tooLarge, incomplete }
  var output = Output.pdf
  var paper = Paper.natural
  var layout = Layout.vertical
  var gap = 0
  // Existing shelf exports promise white paper. A capture batch keeps
  // transparent window margins, native pixel precision and wide-gamut color.
  var preservesTransparency = false

  private func pixels(_ file: ShelfImageInput) throws -> CGImage {
    try preservesTransparency ? ShelfImages.capturePixels(file) : ShelfImages().pixels(file)
  }

  private static func fit(_ size: CGSize, inside frame: CGRect) -> CGRect {
    let scale = min(frame.width / size.width, frame.height / size.height)
    let width = size.width * scale
    let height = size.height * scale
    return CGRect(
      x: frame.midX - width / 2, y: frame.midY - height / 2, width: width, height: height)
  }
  private func pdf(_ files: [ShelfImageInput], into consumer: CGDataConsumer, progress: @Sendable (Int) async -> Void)
    async throws
  {
    guard let context = CGContext(consumer: consumer, mediaBox: nil, nil) else {
      throw Failure.incomplete
    }
    do {
      for (i, file) in files.enumerated() {
        try Task.checkCancellation()
        try autoreleasepool {
          let image = try pixels(file)
          let size = CGSize(width: image.width, height: image.height)
          var rect = CGRect(origin: .zero, size: paper.page(for: size))
          let box = Data(bytes: &rect, count: MemoryLayout<CGRect>.size)
          context.beginPDFPage([kCGPDFContextMediaBox: box] as CFDictionary)
          if !preservesTransparency {
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(rect)
          }
          context.draw(image, in: Self.fit(size, inside: rect))
          context.endPDFPage()
        }
        await progress(i + 1)
      }
    } catch {
      context.closePDF()
      throw error
    }
    context.closePDF()
  }

  func plan(_ sizes: [CGSize]) throws -> (canvas: CGSize, frames: [CGRect]) {
    guard !sizes.isEmpty, (0...100).contains(gap),
      let w = sizes.map(\.width).max(), let h = sizes.map(\.height).max()
    else { throw Failure.incomplete }
    let space = CGFloat(gap)
    let columns = Int(ceil(sqrt(Double(sizes.count))))
    let rows = (sizes.count + columns - 1) / columns
    let canvas: CGSize
    switch layout {
    case .vertical:
      canvas = CGSize(
        width: w, height: sizes.reduce(0) { $0 + $1.height } + space * CGFloat(sizes.count - 1))
    case .horizontal:
      canvas = CGSize(
        width: sizes.reduce(0) { $0 + $1.width } + space * CGFloat(sizes.count - 1), height: h)
    case .grid:
      canvas = CGSize(
        width: CGFloat(columns) * (w + space) - space, height: CGFloat(rows) * (h + space) - space)
    }
    guard canvas.width > 0, canvas.height > 0, max(canvas.width, canvas.height) <= 32767,
      canvas.width * canvas.height <= 50_000_000
    else { throw Failure.tooLarge }
    var offset: CGFloat = 0
    let frames = sizes.enumerated().map { i, size -> CGRect in
      switch layout {
      case .vertical:
        defer { offset += size.height + space }
        return CGRect(
          x: floor((w - size.width) / 2), y: canvas.height - offset - size.height,
          width: size.width, height: size.height)
      case .horizontal:
        defer { offset += size.width + space }
        return CGRect(
          x: offset, y: floor((h - size.height) / 2), width: size.width, height: size.height)
      case .grid:
        let cell = CGRect(
          x: CGFloat(i % columns) * (w + space), y: CGFloat(rows - 1 - i / columns) * (h + space),
          width: w, height: h)
        return Self.fit(size, inside: cell)
      }
    }
    return (canvas, frames)
  }

  // End the bitmap context's lifetime before Image I/O starts encoding.
  // Keeping both alive forces Quartz to copy the entire long image.
  private func collageImage(_ files: [ShelfImageInput], progress: @Sendable (Int) async -> Void)
    async throws -> CGImage
  {
    var wide = false, high = false
    let sizes = try files.map { file in
      try Task.checkCancellation()
      return try autoreleasepool {
        let (source, size) = try ShelfImages.inspect(file)
        // Inspect without caching full frames. One common canvas must fit even
        // the widest-gamut and highest-depth member of a mixed-display batch.
        if preservesTransparency, !wide || !high {
          let options = [kCGImageSourceShouldCache: false] as CFDictionary
          guard let image = CGImageSourceCreateImageAtIndex(source, 0, options)
          else { throw ShelfImages.Failure.input(file.url.lastPathComponent) }
          wide = wide || image.colorSpace?.isWideGamutRGB == true
          high = high || image.bitsPerComponent > 8
        }
        return size
      }
    }
    let (size, frames) = try plan(sizes)
    let alpha: CGImageAlphaInfo = preservesTransparency ? .premultipliedLast : .noneSkipLast
    let flags = alpha.rawValue | (high ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
    guard let space = CGColorSpace(name: wide ? CGColorSpace.displayP3 : CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: high ? 16 : 8,
        bytesPerRow: 0, space: space, bitmapInfo: flags)
    else { throw Failure.tooLarge }
    let canvas = CGRect(origin: .zero, size: size)
    if preservesTransparency {
      context.clear(canvas)
    } else {
      context.setFillColor(gray: 1, alpha: 1)
      context.fill(canvas)
    }
    context.interpolationQuality = preservesTransparency && layout != .grid ? .none : .high
    for (i, file) in files.enumerated() {
      try Task.checkCancellation()
      try autoreleasepool {
        let image = try pixels(file)
        guard CGSize(width: image.width, height: image.height) == sizes[i] else {
          throw ShelfImages.Failure.sourceChanged
        }
        context.draw(image, in: frames[i])
      }
      await progress(i + 1)
    }
    try Task.checkCancellation()
    guard let image = context.makeImage() else { throw Failure.incomplete }
    return image
  }
  private func collage(_ files: [ShelfImageInput], into consumer: CGDataConsumer, progress: @Sendable (Int) async -> Void)
    async throws
  {
    let image = try await collageImage(files, progress: progress)
    try Task.checkCancellation()
    guard let writer = CGImageDestinationCreateWithDataConsumer(
      consumer, UTType.png.identifier as CFString, 1, nil)
    else { throw Failure.incomplete }
    CGImageDestinationAddImage(writer, image, [kCGImageDestinationEmbedThumbnail: false] as CFDictionary)
    guard CGImageDestinationFinalize(writer) else { throw Failure.incomplete }
  }

  // The normal vertical layout does not resample its inputs. Write one row
  // at a time so a four-screen strip never needs a four-screen bitmap.
  private func vertical(_ inputs: [PNGStripSource], into file: ImageWriteStream,
                        progress: @Sendable (Int) async -> Void) async throws {
    let (size, frames) = try plan(inputs.map { CGSize(width: $0.width, height: $0.height) })
    let width = Int(size.width)
    // Match the full-image canvas. The widest gamut and deepest samples
    // may come from different captures in a mixed-display selection.
    let wide = preservesTransparency && inputs.contains {
      CGColorSpace(name: $0.profile.name)?.isWideGamutRGB == true
    }
    let depth = preservesTransparency && inputs.contains { $0.componentDepth == 16 } ? 16 : 8
    let bytesPerPixel = 4 * (depth / 8)
    let color: PNGScanlines.Profile = wide ? .displayP3 : .sRGB
    let encoder = try PNGScanlines(width: width, height: Int(size.height), profile: color, depth: depth) { block in
      try autoreleasepool { try file.write(contentsOf: block) }
    }
    let blank = Data(repeating: preservesTransparency ? 0 : 255, count: width * bytesPerPixel)
    for (index, input) in inputs.enumerated() {
      try Task.checkCancellation()
      if index > 0 && gap > 0 {
        try blank.withUnsafeBytes { row in
          for _ in 0..<gap { try encoder.append(row, rowBytes: row.count, rows: 1, premultiplied: false) }
        }
      }
      let start = Int(frames[index].minX) * bytesPerPixel
      var line = blank
      try input.readRows(convertedTo: color, depth: depth) { row in
        guard row.count == input.width * bytesPerPixel else { throw Failure.incomplete }
        if input.width == width && preservesTransparency {
          try encoder.append(row, rowBytes: row.count, rows: 1, premultiplied: false)
          return
        }
        try line.withUnsafeMutableBytes { (dest: UnsafeMutableRawBufferPointer) in
          let target = dest.baseAddress!.advanced(by: start)
          target.copyMemory(from: row.baseAddress!, byteCount: row.count)
          if !preservesTransparency {
            let pixels = target.assumingMemoryBound(to: UInt8.self)
            for i in stride(from: 0, to: row.count, by: 4) where pixels[i + 3] < 255 {
              let alpha = pixels[i + 3]
              for j in i..<(i + 3) {
                pixels[j] = PNGStripSource.overWhite(pixels[j], alpha: alpha)
              }
              pixels[i + 3] = 255
            }
          }
          try encoder.append(UnsafeRawBufferPointer(dest), rowBytes: dest.count, rows: 1, premultiplied: false)
        }
      }
      await progress(index + 1)
    }
    try encoder.finish()
  }

  private func stream(_ files: [ShelfImageInput], destination: ShelfImageDestination, name: String,
                      progress: @Sendable (Int) async -> Void) async throws -> ShelfImageStage? {
    guard output == .collage ? layout == .vertical : paper == .natural else { return nil }
    var inputs: [PNGStripSource] = []
    for file in files {
      // Only flattened captures opt into the additional system PNG headers.
      let source = try autoreleasepool {
        try PNGStripSource(file) ?? (preservesTransparency ? PNGStripSource(rgbCapture: file) : nil)
      }
      guard let input = source else { return nil }
      inputs.append(input)
    }
    let stage = try ShelfImageStage(in: destination)
    do {
      try await stage.streamFile(name) { file in
        switch output {
        case .collage:
          try await vertical(inputs, into: file, progress: progress)
        case .pdf:
          let pages = inputs.map { paper.page(for: CGSize(width: $0.width, height: $0.height)) }
          try await ScanlinePDF.write(inputs, pages: pages, into: file, preserveTransparency: preservesTransparency,
                                      progress: progress)
        }
      }
      return stage
    } catch PNGStripSource.Failure.unsupported {
      // A third-party PNG may require additional metadata or color handling.
      // The private partial output is discarded before the ImageIO retry.
      return nil
    }
  }

  private actor Progress {
    private var completed = 0
    func advance(to value: Int) -> Bool {
      guard value > completed else { return false }
      completed = value
      return true
    }
  }

  @concurrent func export(
    _ files: [URL], to folder: URL, progress: @Sendable (Int) async -> Void = { _ in }
  ) async throws -> URL {
    let destination = try ShelfImageDestination(folder)
    return try await export(selection: files.map(ShelfImageInput.init), to: destination, progress: progress)
  }

  @concurrent func export(
    selection files: [ShelfImageInput], to destination: ShelfImageDestination,
    progress: @Sendable (Int) async -> Void
  ) async throws -> URL {
    try await published(selection: files, to: destination, progress: progress).url
  }

  @concurrent func published(
    selection files: [ShelfImageInput], to destination: ShelfImageDestination,
    progress: @Sendable (Int) async -> Void
  ) async throws -> ShelfImageInput {
    try Task.checkCancellation()
    guard !files.isEmpty else { throw Failure.incomplete }
    let suffix = output == .pdf ? "pdf" : "png"
    let stem = output == .pdf ? "七巧文档" : "七巧拼图"
    let name = stem + "." + suffix
    // An unfamiliar filter can be discovered on a later page. A retry must
    // never replay prior callbacks or move the user's progress backwards.
    let cursor = Progress()
    @Sendable func report(_ value: Int) async {
      if await cursor.advance(to: value) { await progress(value) }
    }
    let stage: ShelfImageStage
    if let streamed = try await stream(files, destination: destination, name: name, progress: report) {
      stage = streamed
    } else {
      stage = try ShelfImageStage(in: destination)
      try await stage.encode(name) { consumer in
        switch output {
        case .pdf: try await pdf(files, into: consumer, progress: report)
        case .collage: try await collage(files, into: consumer, progress: report)
        }
      }
    }
    try Task.checkCancellation()
    let file = try stage.verifiedFile(name)
    if output == .pdf {
      guard let doc = CGPDFDocument(file as CFURL),
        doc.numberOfPages == files.count else { throw Failure.incomplete }
    } else if preservesTransparency {
      guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
        CGImageSourceGetType(source) as String? == UTType.png.identifier,
        CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete
      else { throw Failure.incomplete }
    }
    for input in files { try input.verify() }
    return try stage.publishFile(stem: stem, suffix: suffix)
  }
}
