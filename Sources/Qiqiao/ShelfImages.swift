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
    case configuration, changed, sourceChanged
    var message: String {
      switch self {
      case .input(let file): "无法读取静态图片 · " + file
      case .multiple(let file): "请移除动图或多页文件 · " + file
      case .limit(let file): "超过 128 MiB 或 5000 万像素 · " + file
      case .encoding(let file): "编码失败，请换一种格式 · " + file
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
    let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
    let size =
      (5...8).contains(orientation)
      ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    return (source, size)
  }

  func pixels(_ file: URL) throws -> CGImage {
    try pixels(ShelfImageInput(file))
  }

  func pixels(_ input: ShelfImageInput) throws -> CGImage {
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

  private func render(_ file: ShelfImageInput) throws -> Data {
    let flat = try pixels(file)
    let name = file.url.lastPathComponent
    let buffer = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        buffer, format.type.identifier as CFString, 1, nil)
    else { throw Failure.encoding(name) }
    let settings: [CFString: Any] =
      format == .png ? [:] : [kCGImageDestinationLossyCompressionQuality: Double(quality) / 100]
    CGImageDestinationAddImage(destination, flat, settings as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw Failure.encoding(name) }
    return buffer as Data
  }

  @concurrent func export(
    _ files: [URL], to folder: URL, progress: @Sendable (Int) async -> Void = { _ in }
  ) async throws -> URL {
    try await export(selection: files.map(ShelfImageInput.init), to: folder, progress: progress)
  }

  @concurrent func export(
    selection files: [ShelfImageInput], to folder: URL, progress: @Sendable (Int) async -> Void
  ) async throws -> URL {
    guard !files.isEmpty, folder.isFileURL, (1...100).contains(quality),
      edge.map({ (1...50000).contains($0) }) ?? true
    else { throw Failure.configuration }
    try Task.checkCancellation()
    let stage = try ShelfImageStage(in: folder)
    for (i, file) in files.enumerated() {
      try Task.checkCancellation()
      try autoreleasepool {
        let bytes = try render(file)
        try Task.checkCancellation()
        let stem = file.url.deletingPathExtension().lastPathComponent
        let filename =
          String(format: "%03d", i + 1) + "-" + (stem.utf8.count <= 200 ? stem : "图片") + "."
          + format.suffix
        try stage.write(bytes, as: filename)
      }
      await progress(i + 1)
    }
    for input in files { try input.verify() }
    return try stage.publish(stem: "七巧图片")
  }
}
