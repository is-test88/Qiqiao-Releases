import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ShelfContent: Sendable, Equatable, Codable {
  case text(String)
  case link(URL)
  case png(Data)

  static let textLimit = 1024 * 1024
  static let pngLimit = 8 * 1024 * 1024
  static let imageInputLimit = 128 * 1024 * 1024

  private enum Failure: LocalizedError {
    case text, link, image, size, output

    var errorDescription: String? {
      switch self {
      case .text: "请提供非空且不超过 1 MiB 的文字"
      case .link: "仅支持不含用户名和密码的 HTTP 或 HTTPS 链接"
      case .image: "请使用完整的单张静态图片"
      case .size: "图片最多 1600 万像素，原图不超过 128 MiB，PNG 不超过 8 MiB"
      case .output: "无法生成 PNG 图片"
      }
    }
  }

  var filename: String {
    let id = UUID().uuidString
    switch self {
    case .text: return "文字-\(id).txt"
    case .link: return "链接-\(id).webloc"
    case .png: return "图片-\(id).png"
    }
  }

  var symbol: String {
    switch self {
    case .text: "doc.text"
    case .link: "link"
    case .png: "photo"
    }
  }

  var title: String {
    switch self {
    case .text(let value):
      let separators = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
      let excerpt = String(value.unicodeScalars.prefix(160))
        .components(separatedBy: separators).filter { !$0.isEmpty }.joined(separator: " ")
      return excerpt.isEmpty ? "文字" : String(excerpt.prefix(40))
    case .link(let url): return Self.host(url).map { String($0.prefix(64)) } ?? "链接"
    case .png: return "图片"
    }
  }

  private static func host(_ url: URL) -> String? {
    guard url.baseURL == nil, url.absoluteString.utf8.count <= textLimit,
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
      parts.user == nil, parts.password == nil,
      let host = parts.host, !host.isEmpty,
      host.rangeOfCharacter(
        from: .whitespacesAndNewlines.union(.controlCharacters)
          .union(CharacterSet(charactersIn: "@/\\?#"))) == nil,
      parts.port.map({ (1...65535).contains($0) }) ?? true
    else { return nil }
    return host
  }

  func validate() throws {
    switch self {
    case .text(let value):
      guard !value.isEmpty, value.utf8.count <= Self.textLimit else { throw Failure.text }
    case .link(let url):
      guard Self.host(url) != nil else { throw Failure.link }
    case .png(let data):
      _ = try Self.decode(data, pngOnly: true)
    }
  }

  func encodedFile() throws -> Data {
    switch self {
    case .text(let value):
      try validate()
      return Data(value.utf8)
    case .link(let url):
      try validate()
      return try PropertyListSerialization.data(
        fromPropertyList: ["URL": url.absoluteString], format: .xml, options: 0)
    case .png(let data):
      // A restored enum may have bypassed image(_:). Never forward its metadata.
      return try Self.encode(Self.decode(data, pngOnly: true))
    }
  }

  static func image(_ data: Data) throws -> ShelfContent {
    .png(try encode(decode(data, pngOnly: false)))
  }

  private static func decode(_ data: Data, pngOnly: Bool) throws -> CGImage {
    try Task.checkCancellation()
    guard data.count <= (pngOnly ? pngLimit : imageInputLimit) else { throw Failure.size }
    let inspect = [kCGImageSourceShouldCache: false] as CFDictionary
    guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, inspect),
      let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
      !pngOnly || type == .png,
      [UTType.png, .jpeg, .tiff, .heic, .heif, .gif, .bmp, .webP].contains(type)
        || type.identifier == "public.avif",
      CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == 1,
      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, inspect) as? [CFString: Any],
      let width = info[kCGImagePropertyPixelWidth] as? Int,
      let height = info[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0
    else { throw Failure.image }
    let orientation = info[kCGImagePropertyOrientation] as? Int ?? 1
    let depth = info[kCGImagePropertyDepth] as? Int ?? 8
    guard (1...8).contains(orientation), (1...16).contains(depth),
      max(width, height) <= 32767, width <= 16_000_000 / height,
      type != .png || data.count <= pngLimit
    else { throw Failure.size }
    try Task.checkCancellation()
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: max(width, height),
      kCGImageSourceShouldCacheImmediately: true,
    ]
    let swap = orientation >= 5
    guard let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      pixels.width == (swap ? height : width), pixels.height == (swap ? width : height),
      pixels.bitsPerPixel <= 64, pixels.bytesPerRow <= imageInputLimit / pixels.height,
      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    else { throw Failure.image }
    try Task.checkCancellation()
    return pixels
  }

  private final class Output {
    var data = Data()
    var full = false
  }

  private static func encode(_ image: CGImage) throws -> Data {
    // A fresh standard-profile buffer keeps orientation and alpha, not EXIF,
    // GPS, source thumbnails or custom profiles. Stop compression at the limit.
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: image.width, height: image.height,
        bitsPerComponent: 8, bytesPerRow: 4 * image.width, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw Failure.output }
    context.setBlendMode(.copy)
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    try Task.checkCancellation()
    guard let flat = context.makeImage() else { throw Failure.output }
    let output = Output()
    var callbacks = CGDataConsumerCallbacks(
      putBytes: { info, bytes, count in
        guard let info else { return 0 }
        let output = Unmanaged<Output>.fromOpaque(info).takeUnretainedValue()
        guard !output.full, count <= ShelfContent.pngLimit - output.data.count else {
          output.full = true
          return 0
        }
        output.data.append(bytes.assumingMemoryBound(to: UInt8.self), count: count)
        return count
      }, releaseConsumer: nil)
    let encoded = withExtendedLifetime(output) {
      guard
        let consumer = CGDataConsumer(
          info: Unmanaged.passUnretained(output).toOpaque(), cbks: &callbacks),
        let destination = CGImageDestinationCreateWithDataConsumer(
          consumer, UTType.png.identifier as CFString, 1, nil)
      else { return false }
      CGImageDestinationAddImage(destination, flat, nil)
      return CGImageDestinationFinalize(destination)
    }
    try Task.checkCancellation()
    guard !output.full else { throw Failure.size }
    guard encoded, !output.data.isEmpty else { throw Failure.output }
    return output.data
  }
}
