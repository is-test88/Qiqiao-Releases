import AppKit
import ImageIO
import UniformTypeIdentifiers

enum ClipImage {
  private static let byteLimit = 16 * 1024 * 1024
  private static let decodedLimit = 48 * 1024 * 1024

  enum Failure: Error, Equatable {
    case unsupported, corrupt, limit, encoding
    var message: String {
      switch self {
      case .unsupported: "请选择单张静态 PNG 或 TIFF 图片，每通道最多 8 位"
      case .corrupt: "图片数据损坏或不完整"
      case .limit: "图片须在 16 MiB、1200 万像素以内，单边不超过 16384 像素"
      case .encoding: "无法生成 PNG 副本"
      }
    }
  }

  enum Action: Sendable { case left, right, horizontal, vertical }

  // Top-left coordinates. Swap axes first, then reflect in final screen coordinates.
  struct Transform: Equatable, Sendable {
    fileprivate var swapped = false
    fileprivate var mirrorX = false
    fileprivate var mirrorY = false

    mutating func apply(_ action: Action) {
      switch action {
      case .horizontal: mirrorX.toggle()
      case .vertical: mirrorY.toggle()
      case .left, .right:
        swapped.toggle()
        swap(&mirrorX, &mirrorY)
        if action == .right { mirrorX.toggle() } else { mirrorY.toggle() }
      }
    }

    fileprivate func afterOrientation(_ orientation: Int) -> Transform {
      var result = Transform(
        swapped: orientation >= 5,
        mirrorX: [2, 3, 6, 7].contains(orientation), mirrorY: [3, 4, 7, 8].contains(orientation))
      if swapped {
        result.swapped.toggle()
        swap(&result.mirrorX, &result.mirrorY)
      }
      if mirrorX { result.mirrorX.toggle() }
      if mirrorY { result.mirrorY.toggle() }
      return result
    }
  }

  private static func payload(_ item: Clip) -> (Data, UTType)? {
    typealias Tag = NSPasteboard.PasteboardType
    guard item.compactText == nil, item.parts.count == 1, let part = item.parts.first,
      part[Tag.fileURL.rawValue] == nil
    else { return nil }
    if let data = part[Tag.png.rawValue] { return (data, .png) }
    if let data = part[Tag.tiff.rawValue] { return (data, .tiff) }
    return nil
  }

  static func supports(_ item: Clip) -> Bool { payload(item) != nil }

  static func checkSize(width: Int, height: Int) throws {
    guard width > 0, height > 0 else { throw Failure.corrupt }
    guard width <= 16384, height <= 16384, width <= 12_000_000 / height else {
      throw Failure.limit
    }
  }

  @concurrent static func render(_ item: Clip, transform: Transform = Transform()) async throws
    -> CGImage
  {
    try Task.checkCancellation()
    guard let (data, type) = payload(item) else { throw Failure.unsupported }
    guard item.parts[0].values.reduce(0, { $0 + $1.count }) <= byteLimit else {
      throw Failure.limit
    }
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, options),
      CGImageSourceGetType(source) as String? == type.identifier,
      CGImageSourceGetStatus(source) == .statusComplete
    else { throw Failure.corrupt }
    guard CGImageSourceGetCount(source) == 1 else { throw Failure.unsupported }
    guard let info = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
      let width = info[kCGImagePropertyPixelWidth] as? Int,
      let height = info[kCGImagePropertyPixelHeight] as? Int
    else { throw Failure.corrupt }
    try checkSize(width: width, height: height)
    let orientation = info[kCGImagePropertyOrientation] as? Int ?? 1
    guard (1...8).contains(orientation), let depth = info[kCGImagePropertyDepth] as? Int,
      (1...8).contains(depth)
    else { throw Failure.unsupported }
    try Task.checkCancellation()
    guard let image = CGImageSourceCreateImageAtIndex(source, 0, options),
      image.width == width, image.height == height
    else { throw Failure.corrupt }
    let result = try pixels(image, transform.afterOrientation(orientation))
    guard CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw Failure.corrupt }
    return result
  }

  @concurrent static func render(_ image: CGImage, transform: Transform = Transform()) async throws
    -> CGImage
  {
    try pixels(image, transform)
  }

  private static func validate(_ image: CGImage) throws {
    try checkSize(width: image.width, height: image.height)
    guard let model = image.colorSpace?.model, [.rgb, .monochrome, .indexed].contains(model),
      image.bitsPerComponent <= 8, [8, 16, 24, 32].contains(image.bitsPerPixel),
      image.bytesPerRow >= image.width * (image.bitsPerPixel / 8)
    else { throw Failure.unsupported }
    guard image.bytesPerRow <= decodedLimit / image.height else { throw Failure.limit }
  }

  // Permute whole encoded pixels without drawing, interpolation or premultiplication.
  // Even the RGB bytes of a fully transparent straight-alpha PNG survive a rotation.
  private static func pixels(_ image: CGImage, _ transform: Transform) throws -> CGImage {
    try Task.checkCancellation()
    try validate(image)
    let width = transform.swapped ? image.height : image.width
    let height = transform.swapped ? image.width : image.height
    let step = image.bitsPerPixel / 8
    let stride = image.bytesPerRow
    guard let space = image.colorSpace, let bytes = image.dataProvider?.data,
      CFDataGetLength(bytes) >= stride * image.height,
      CFDataGetLength(bytes) <= decodedLimit
    else { throw Failure.corrupt }
    let input = bytes as Data
    var output = Data(count: width * height * step)
    try input.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
      try output.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) in
        guard let src = source.baseAddress, let dst = target.baseAddress else {
          throw Failure.corrupt
        }
        let dx = (transform.swapped ? stride : step) * (transform.mirrorX ? -1 : 1)
        let dy = (transform.swapped ? step : stride) * (transform.mirrorY ? -1 : 1)
        let start = (dx < 0 ? (1 - width) * dx : 0) + (dy < 0 ? (1 - height) * dy : 0)
        for y in 0..<height {
          if y % 32 == 0 { try Task.checkCancellation() }
          let row = src + start + y * dy
          let dest = dst + y * width * step
          if dx == step {
            dest.copyMemory(from: row, byteCount: width * step)
          } else {
            for x in 0..<width {
              (dest + x * step).copyMemory(from: row + x * dx, byteCount: step)
            }
          }
        }
      }
    }
    try Task.checkCancellation()
    guard let provider = CGDataProvider(data: output as CFData),
      let result = CGImage(
        width: width, height: height, bitsPerComponent: image.bitsPerComponent,
        bitsPerPixel: image.bitsPerPixel, bytesPerRow: width * step, space: space,
        bitmapInfo: image.bitmapInfo, provider: provider, decode: image.decode,
        shouldInterpolate: false, intent: image.renderingIntent)
    else { throw Failure.encoding }
    return result
  }

  // Stop accumulating encoded bytes at the clipboard limit, even for noisy images.
  private final class PNGBuffer {
    var data = Data()
    var overflow = false
  }

  @concurrent static func output(_ image: CGImage) async throws -> Clip {
    try Task.checkCancellation()
    try validate(image)
    let buffer = PNGBuffer()
    var callbacks = CGDataConsumerCallbacks(
      putBytes: { info, bytes, count in
        guard let info else { return 0 }
        let buffer = Unmanaged<PNGBuffer>.fromOpaque(info).takeUnretainedValue()
        guard !buffer.overflow, count <= ClipImage.byteLimit - buffer.data.count else {
          buffer.overflow = true
          return 0
        }
        buffer.data.append(bytes.assumingMemoryBound(to: UInt8.self), count: count)
        return count
      }, releaseConsumer: nil)
    let encoded = withExtendedLifetime(buffer) {
      guard
        let consumer = CGDataConsumer(
          info: Unmanaged.passUnretained(buffer).toOpaque(),
          cbks: &callbacks),
        let dest = CGImageDestinationCreateWithDataConsumer(
          consumer, UTType.png.identifier as CFString, 1, nil)
      else { return false }
      CGImageDestinationAddImage(dest, image, nil)
      return CGImageDestinationFinalize(dest)
    }
    try Task.checkCancellation()
    guard !buffer.overflow else { throw Failure.limit }
    guard encoded, !buffer.data.isEmpty else { throw Failure.encoding }
    return Clip(
      parts: [[NSPasteboard.PasteboardType.png.rawValue: buffer.data]],
      title: "图片 \(image.width) × \(image.height)", source: "七巧", size: buffer.data.count)
  }
}
