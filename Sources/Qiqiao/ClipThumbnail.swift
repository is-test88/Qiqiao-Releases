import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// Bound the path even when a large image is opened in the preview.
struct TransparencyTiles: Shape {
  let minimumSide: CGFloat
  func path(in rect: CGRect) -> Path {
    let side = max(minimumSide, max(rect.width, rect.height) / 64)
    var tiles = Path()
    for row in 0..<Int(ceil(rect.height / side)) {
      for x in stride(from: rect.minX + CGFloat(row % 2) * side, to: rect.maxX, by: side * 2) {
        tiles.addRect(CGRect(x: x, y: rect.minY + CGFloat(row) * side, width: side, height: side))
      }
    }
    return tiles
  }
}

struct ClipThumbnail: View {
  let item: Clip
  let pixels: Int

  private struct Request: Equatable {
    let id: UUID
    let created: Date
    let pixels: Int
  }
  @State private var preview: (request: Request, image: CGImage?)?

  var body: some View {
    let request = Request(id: item.id, created: item.created, pixels: pixels)
    ZStack {
      if let preview, preview.request == request {
        if let image = preview.image {
          Image(decorative: image, scale: 1)
            .resizable().scaledToFit()
            .background { checkerboard }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("剪贴板图片预览")
        } else {
          Label("无法预览", systemImage: "exclamationmark.triangle").font(.caption)
            .foregroundStyle(Color.clayCaption).accessibilityLabel("图片无法预览")
        }
      } else {
        Image(systemName: "photo").foregroundStyle(Color.clayCaption).accessibilityLabel("正在读取图片")
      }
    }
    .task(id: request) {
      let result = await Self.decode(item, pixels: pixels)
      guard !Task.isCancelled else { return }
      preview = (request, result)
    }
    .onDisappear { preview = nil }
  }

  private var checkerboard: some View {
    TransparencyTiles(minimumSide: 6).fill(.black.opacity(0.08))
    .background(Color.white).clipped()
  }

  nonisolated static func readingImage(_ item: Clip) async -> CGImage? {
    await ThumbnailDecoder.shared.read(item, pixels: 4096, reading: true)
  }

  nonisolated static func decode(_ item: Clip, pixels: Int) async -> CGImage? {
    await ThumbnailDecoder.shared.read(item, pixels: pixels)
  }
}

// Serial, off the main actor. Scrolling cancels queued work before ImageIO runs.
// Never follow URLs or retain clipboard images in a shared cache.
private actor ThumbnailDecoder {
  static let shared = ThumbnailDecoder()

  func read(_ item: Clip, pixels: Int, reading: Bool = false) -> CGImage? {
    guard !Task.isCancelled, pixels > 0, ClipImage.supports(item), let part = item.parts.first,
      part.values.reduce(0, { $0 + $1.count }) <= 16 * 1024 * 1024
    else { return nil }
    for type in [UTType.png, .tiff] {
      guard let data = part[type.identifier], !data.isEmpty, !Task.isCancelled else { continue }
      if let image = autoreleasepool(invoking: {
        thumbnail(data, type: type, limit: min(pixels, reading ? 4096 : 1536))
      }) {
        return Task.isCancelled ? nil : image
      }
    }
    return nil
  }

  private func thumbnail(_ data: Data, type: UTType, limit: Int) -> CGImage? {
    let inspect = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, inspect),
      CGImageSourceGetType(source) as String? == type.identifier,
      CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == 1,
      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, inspect) as? [CFString: Any],
      let width = info[kCGImagePropertyPixelWidth] as? Int,
      let height = info[kCGImagePropertyPixelHeight] as? Int,
      (try? ClipImage.checkSize(width: width, height: height)) != nil,
      let depth = info[kCGImagePropertyDepth] as? Int, (1...8).contains(depth),
      (1...8).contains(info[kCGImagePropertyOrientation] as? Int ?? 1), !Task.isCancelled
    else { return nil }
    // Long screenshots can use more vertical pixels without increasing the square thumbnail budget.
    let aspect = Double(max(width, height)) / Double(min(width, height))
    let edge = min(limit, Int((1536.0 * 1536.0 * aspect).squareRoot()))
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: min(edge, max(width, height)),
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
      max(image.width, image.height) <= edge
    else { return nil }
    return image
  }
}
