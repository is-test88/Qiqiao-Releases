import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ShelfImages: Sendable {
  enum Format: String, CaseIterable, Sendable {
    case png = "PNG"
    case jpeg = "JPEG"
    case heic = "HEIC"
    var type: UTType {
      switch self {
      case .png: .png
      case .jpeg: .jpeg
      case .heic: .heic
      }
    }
    var suffix: String { self == .jpeg ? "jpg" : rawValue.lowercased() }
  }
  var format = Format.png
  var edge: Int? = nil
  var quality = 85

  enum Failure: Error, Equatable {
    case input(String)
    case multiple(String)
    case limit(String)
    case encoding(String)
    case configuration, changed, sourceChanged, heicUnavailable, heicLayout
    var message: String { displayMessage { $0 } }

    func displayMessage(naming name: (String) -> String?) -> String {
      switch self {
      case .input(let file), .multiple(let file): name(file).map { rowMessage + "「\($0)」" } ?? rowMessage
      case .limit(let file): name(file).map { "「\($0)」" + rowMessage } ?? rowMessage
      case .encoding(let file): name(file).map { "无法转换「\($0)」，请换一种格式" } ?? rowMessage
      default: rowMessage
      }
    }

    // A reading row already has a display name. Its backing file may be a
    // private scratch copy, so derive the reason without touching that name.
    var rowMessage: String {
      switch self {
      case .input: "无法读取静态图片"
      case .multiple: "请移除动图或多页文件"
      case .limit: "超过 128 MiB 或 5000 万像素"
      case .encoding: "无法转换，请换一种格式"
      case .heicUnavailable: "无法为大图准备 HEIC 编码，请检查临时空间或改用 JPEG"
      case .heicLayout: "这张截图无法按当前尺寸转成 HEIC，请缩小尺寸或改用 JPEG"
      case .sourceChanged: "原图已变化，请返回重新选择"
      case .changed: "导出位置或内容已变化，请检查目标文件夹后重试"
      case .configuration: "请检查图片和尺寸设置"
      }
    }
  }

  static func inspect(_ input: ShelfImageInput) throws -> (CGImageSource, CGSize) {
    let name = input.url.lastPathComponent
    let source = try input.source()
    guard
      let type = CGImageSourceGetType(source), UTType(type as String)?.conforms(to: .image) == true,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0
    else { throw Failure.input(name) }
    guard CGImageSourceGetCount(source) == 1 else { throw Failure.multiple(name) }
    guard width <= 50_000_000 / height else { throw Failure.limit(name) }
    // Some partial PNGs pass both ImageIO status checks. Reject them
    // before a metadata or color-space fallback can commit empty rows.
    if type as String == UTType.png.identifier, try !ExportRasterAudit.readablePNG(.file(input)) {
      throw Failure.input(name)
    }
    let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
    let size =
      (5...8).contains(orientation)
      ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    return (source, size)
  }

  func pixels(_ file: URL) throws -> CGImage {
    try pixels(ShelfImageInput(file))
  }

  // A thumbnail decode can reduce a 16-bit original to 8 bits. Only for the
  // upright flattened captures, use the shared clean full-depth raster path.
  static func capturePixels(_ input: ShelfImageInput) throws -> CGImage {
    let (source, size) = try inspect(input)
    guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      CGSize(width: image.width, height: image.height) == size,
      let clean = Flatten.image(image, marks: []),
      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    else { throw Failure.input(input.url.lastPathComponent) }
    try input.verify()
    return clean
  }

  func pixels(_ input: ShelfImageInput) throws -> CGImage {
    if format != .png, let edge, let image = try PNGStripThumbnail.image(input, edge: edge) {
      return image
    }
    return try decodedPixels(input)
  }

  private func decodedPixels(_ input: ShelfImageInput) throws -> CGImage {
    let name = input.url.lastPathComponent
    let (source, size) = try Self.inspect(input)
    let longest = Int(max(size.width, size.height))
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: min(edge ?? longest, longest),
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    else { throw Failure.input(name) }
    try Task.checkCancellation()
    // Build a fresh pixel buffer and standard profile. Never forward source metadata or thumbnails.
    let alpha: CGImageAlphaInfo = format == .png ? .premultipliedLast : .noneSkipLast
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: alpha.rawValue)
    else { throw Failure.encoding(name) }
    let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    if format != .png {
      context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
      context.fill(rect)
    } else {
      context.clear(rect)
    }
    context.draw(image, in: rect)
    guard let flat = context.makeImage() else { throw Failure.encoding(name) }
    try input.verify()
    return flat
  }

  private var valid: Bool {
    (1...100).contains(quality) && (edge.map { (1...50000).contains($0) } ?? true)
  }

  func render(_ input: ShelfImageInput, capture: Bool = false, write: @escaping (Data) throws -> Void) throws {
    guard valid else { throw Failure.configuration }
    try Task.checkCancellation()
    let strips = try ShelfCompression(input, edge: edge, rgbCapture: capture)
    if format == .png, try strips?.png(write: write) == true {
      try input.verify()
      return
    }
    if capture, format == .heic {
      if let strips {
        if try strips.isolatedHEIC(quality: quality, write: write) {
          try input.verify()
          return
        }
      } else {
        // Unknown layouts must not silently fall through to a full-sized
        // ImageIO conversion in the app when isolation is required.
        let (_, size) = try Self.inspect(input)
        let scale = min(1, CGFloat(edge ?? 50_000) / max(size.width, size.height))
        guard ceil(size.width * scale) * ceil(size.height * scale) < CGFloat(CaptureHEIC.minimumPixels)
        else { throw Failure.heicLayout }
      }
    }
    let raster = try format == .png ? nil : strips?.rgb(capture: capture)
    let image = try raster ?? decodedPixels(input)
    try ShelfCompressionSink(write).encode(image, options: self, name: input.url.lastPathComponent)
    try input.verify()
  }

  func render(_ input: ShelfImageInput) throws -> Data {
    var buffer = Data()
    try render(input) { buffer.append($0) }
    return buffer
  }

  @concurrent func export(
    _ files: [URL], to folder: URL, progress: @Sendable (Int) async -> Void = { _ in }
  ) async throws -> URL {
    let destination = try ShelfImageDestination(folder)
    return try await export(selection: files.map(ShelfImageInput.init), to: destination, progress: progress)
  }

  @concurrent func export(
    selection files: [ShelfImageInput], to destination: ShelfImageDestination,
    names: ShelfFileNames = ShelfFileNames(), progress: @Sendable (Int) async -> Void
  ) async throws -> URL {
    guard !files.isEmpty, valid else { throw Failure.configuration }
    try Task.checkCancellation()
    let stage = try ShelfImageStage(in: destination)
    for (i, file) in files.enumerated() {
      try Task.checkCancellation()
      let stem = names.stem(file.url)
      let filename =
        String(format: "%03d", i + 1) + "-" + (stem.utf8.count <= 200 ? stem : "图片") + "."
        + format.suffix
      try await stage.streamFile(filename) { stream in
        try autoreleasepool { try render(file, write: stream.write(contentsOf:)) }
      }
      await progress(i + 1)
    }
    for input in files { try input.verify() }
    return try stage.publish(stem: "七巧图片")
  }
}
