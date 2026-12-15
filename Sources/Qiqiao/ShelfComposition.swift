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
        return CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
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
          let image = try ShelfImages().pixels(file)
          let size = CGSize(width: image.width, height: image.height)
          var rect = CGRect(origin: .zero, size: paper.page(for: size))
          let box = Data(bytes: &rect, count: MemoryLayout<CGRect>.size)
          context.beginPDFPage([kCGPDFContextMediaBox: box] as CFDictionary)
          context.setFillColor(gray: 1, alpha: 1)
          context.fill(rect)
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

  private func collage(_ files: [ShelfImageInput], into consumer: CGDataConsumer, progress: @Sendable (Int) async -> Void)
    async throws
  {
    let sizes = try files.map { file in
      try Task.checkCancellation()
      return try autoreleasepool { try ShelfImages.inspect(file).1 }
    }
    let (size, frames) = try plan(sizes)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
        bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { throw Failure.tooLarge }
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(origin: .zero, size: size))
    context.interpolationQuality = .high
    for (i, file) in files.enumerated() {
      try Task.checkCancellation()
      try autoreleasepool {
        let image = try ShelfImages().pixels(file)
        guard CGSize(width: image.width, height: image.height) == sizes[i] else {
          throw ShelfImages.Failure.sourceChanged
        }
        context.draw(image, in: frames[i])
      }
      await progress(i + 1)
    }
    try Task.checkCancellation()
    guard let image = context.makeImage(),
      let writer = CGImageDestinationCreateWithDataConsumer(
        consumer, UTType.png.identifier as CFString, 1, nil)
    else { throw Failure.incomplete }
    CGImageDestinationAddImage(writer, image, nil)
    guard CGImageDestinationFinalize(writer) else { throw Failure.incomplete }
  }

  @concurrent func export(
    _ files: [URL], to folder: URL, progress: @Sendable (Int) async -> Void = { _ in }
  ) async throws -> URL {
    try await export(selection: files.map(ShelfImageInput.init), to: folder, progress: progress)
  }

  @concurrent func export(
    selection files: [ShelfImageInput], to folder: URL, progress: @Sendable (Int) async -> Void
  ) async throws -> URL {
    try Task.checkCancellation()
    guard folder.isFileURL, !files.isEmpty else { throw Failure.incomplete }
    let stage = try ShelfImageStage(in: folder)
    let suffix = output == .pdf ? "pdf" : "png"
    let stem = output == .pdf ? "七巧文档" : "七巧拼图"
    let name = stem + "." + suffix
    try await stage.encode(name) { consumer in
      switch output {
      case .pdf: try await pdf(files, into: consumer, progress: progress)
      case .collage: try await collage(files, into: consumer, progress: progress)
      }
    }
    try Task.checkCancellation()
    if output == .pdf {
      guard let doc = CGPDFDocument(try stage.verifiedFile(name) as CFURL),
        doc.numberOfPages == files.count else { throw Failure.incomplete }
    }
    for input in files { try input.verify() }
    return try stage.publish(stem: stem, suffix: suffix)
  }
}
