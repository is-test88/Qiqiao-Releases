import AppKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

struct CaptureImageImport {
  enum Failure: String, Error {
    case changed = "剪贴板内容已变化，已取消打开"
    case empty = "剪贴板没有可编辑的图片"
    case multiple = "请一次复制一张图片或一个图片文件"
    case protected = "无法打开受保护的剪贴板内容"
    case unreadable = "文件不可读取，请重新选择本地图片"
    case invalid = "图片格式不支持或数据不完整"
    case limit = "图片须在 128 MiB、5000 万像素以内，单边不超过 32767 像素"
  }

  struct Result: Sendable {
    let image: CGImage
    let frames: Int
    var title: String? { frames > 1 ? "仅编辑第 1 帧（共 \(frames) 帧）" : nil }
  }

  private static let byteLimit = 128 * 1024 * 1024
  private enum Input: Sendable {
    case bytes(Data, UTType)
    case file(URL)
  }
  private let input: Input
  private let board: NSPasteboard?
  private let version: Int?

  init(file: URL) {
    input = .file(file)
    board = nil
    version = nil
  }

  @MainActor init(board: NSPasteboard, scope: ClipRecordingScope = ClipRecordingScope.active) throws {
    self.board = board
    version = board.changeCount
    guard let items = board.pasteboardItems, let item = items.first else { throw Failure.empty }
    guard items.count == 1 else { throw Failure.multiple }
    guard Clip.allowsTags(item.types.map(\.rawValue), scope: scope) else { throw Failure.protected }
    // Finder may also offer a preview. Open the original file, not its thumbnail.
    if item.types.contains(.fileURL) {
      guard
        let urls = board.readObjects(
          forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
        urls.count == 1, let url = urls.first
      else { throw Failure.unreadable }
      input = .file(url)
    } else if let png = item.data(forType: .png) {
      input = .bytes(png, .png)
    } else if let tiff = item.data(forType: .tiff) {
      input = .bytes(tiff, .tiff)
    } else {
      throw Failure.empty
    }
    try checkCurrent()
  }

  @MainActor func checkCurrent() throws {
    try Task.checkCancellation()
    guard board?.changeCount == version else { throw Failure.changed }
  }

  @MainActor func load() async throws -> Result {
    try checkCurrent()
    do {
      let result = try await Self.render(input)
      try checkCurrent()
      return result
    } catch {
      try checkCurrent()
      throw error
    }
  }

  static func checkSize(width: Int, height: Int) throws {
    guard width > 0, height > 0 else { throw Failure.invalid }
    guard max(width, height) <= 32767, width <= 50_000_000 / height else { throw Failure.limit }
  }

  @concurrent private static func render(_ input: Input) async throws -> Result {
    try Task.checkCancellation()
    let data: Data
    let expected: UTType?
    switch input {
    case .bytes(let bytes, let type):
      data = bytes
      expected = type
    case .file(let file):
      data = try read(file)
      expected = nil
    }
    try Task.checkCancellation()
    guard data.count <= byteLimit else { throw Failure.limit }
    let inspect = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, inspect),
      CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) > 0,
      let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
      type.conforms(to: .image), expected == nil || type == expected,
      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, inspect) as? [CFString: Any],
      let width = info[kCGImagePropertyPixelWidth] as? Int,
      let height = info[kCGImagePropertyPixelHeight] as? Int
    else { throw Failure.invalid }
    try checkSize(width: width, height: height)
    // A complete ImageIO status can still mean missing scanlines have been
    // replaced by clear pixels. Validate both file and clipboard inputs before
    // drawing. Animated documents retain their explicit first-frame policy.
    let orientation = info[kCGImagePropertyOrientation] as? Int ?? 1
    if type == .png {
      var animation: PNGFirstFrame?
      guard try ExportRasterAudit.readableFirstFrame(data, animation: { animation = $0 }) else { throw Failure.invalid }
      if let animation {
        try checkSize(width: animation.canvasWidth, height: animation.canvasHeight)
        return try Result(image: animation.decode(data, orientation: orientation), frames: animation.count)
      }
    }
    let swap = orientation >= 5
    try Task.checkCancellation()
    let options: [CFString: Any] = [
      kCGImageSourceThumbnailMaxPixelSize: max(width, height),
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard (1...8).contains(orientation),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      image.width == (swap ? height : width), image.height == (swap ? width : height),
      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    else { throw Failure.invalid }
    try Task.checkCancellation()
    return Result(image: image, frames: CGImageSourceGetCount(source))
  }

  private static func read(_ file: URL) throws -> Data {
    guard file.isFileURL,
      file.host == nil || file.host == "" || file.host?.lowercased() == "localhost",
      file.path.hasPrefix("/"), !file.path.utf8.contains(0)
    else { throw Failure.unreadable }
    let granted = file.startAccessingSecurityScopedResource()
    defer { if granted { file.stopAccessingSecurityScopedResource() } }
    let fd = file.withUnsafeFileSystemRepresentation { path -> Int32 in
      guard let path else { return -1 }
      return Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
    }
    guard fd >= 0 else { throw Failure.unreadable }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Failure.unreadable }
    guard info.st_size <= byteLimit else { throw Failure.limit }
    guard let bytes = try handle.read(upToCount: Int(info.st_size) + 1),
      bytes.count == info.st_size
    else { throw Failure.invalid }
    return bytes
  }
}
