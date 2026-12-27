import ImageIO
import SwiftUI

/// Read only the verified, flattened version. Serialize thumbnail decoding and
/// drop each view's bitmap when it leaves the screen; no disk thumbnail cache.
actor ShotBatchPreviewReader {
  static let shared = ShotBatchPreviewReader()
  enum Mode: Sendable { case thumbnail, automatic, fit, detail }
  struct Result: Sendable {
    let image: CGImage
    let original: CGSize
    let detail: Bool
    let long: Bool
    let sections: Bool
    var vertical: Bool { original.height > original.width }
  }

  func read(_ input: ShelfImageInput, mode: Mode) throws -> Result {
    try read(input, mode: mode, fitEdge: 2048)
  }

  func read(_ input: ShelfImageInput, mode: Mode, fitEdge: Int, viewport: CGSize? = nil) throws -> Result {
    try Task.checkCancellation()
    return try autoreleasepool {
      let strips = try PNGStripSource(rgbCapture: input)
      var fallback: CGImageSource?
      let size: CGSize
      if let strips {
        size = CGSize(width: strips.width, height: strips.height)
      } else {
        (fallback, size) = try ShelfImages.inspect(input)
      }
      // At minimum panel size these would otherwise be a strip < 50 pt wide
      // or tall. Open at the beginning, with the whole image one click away.
      let long = size.height >= size.width * 4 || size.width >= size.height * 8
      let detail = mode == .detail || (mode == .automatic && long)
      // A 4K bitmap would retain 33 MB just to inspect one paragraph. Large
      // native captures keep an overview and decode the visible section.
      let longest = max(size.width, size.height)
      let ratio = longest / min(size.width, size.height)
      let thumbEdge = long ? min(3072, Int(96 * ratio)) : 240
      let sections = detail && strips != nil && size.width * size.height > 1_500_000
      var fit = min(2048, max(1, fitEdge))
      if let viewport, viewport.width > 0, viewport.height > 0 {
        // A tall shot in a wide window is limited by the shorter side of
        // the viewport. Decode the pixels the aspect-fit view can display.
        let factor = min(1, viewport.width / size.width, viewport.height / size.height)
        fit = min(fit, max(1, Int(ceil(longest * factor))))
      }
      let edge = mode == .thumbnail ? thumbEdge : detail ? (sections ? min(1024, fit) : 8192) : fit
      let scale = min(1, sqrt(9_000_000 / (size.width * size.height)))
      let limit = min(edge, Int(longest * scale))
      var image: CGImage
      var useSections = false
      if let strips, let reduced = try PNGStripThumbnail.image(strips, edge: limit,
        name: input.url.lastPathComponent, transparent: true) {
        image = reduced
        useSections = sections
      } else {
        let source = try fallback ?? ShelfImages.inspect(input).0
        let options: [CFString: Any] = [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceShouldCacheImmediately: true,
          kCGImageSourceThumbnailMaxPixelSize: detail ? min(8192, Int(longest * scale)) : limit,
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
          CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw ShelfImages.Failure.input(input.url.lastPathComponent) }
        image = decoded
      }
      if mode == .thumbnail && long {
        let side = min(image.width, image.height)
        image = image.cropping(to: CGRect(x: 0, y: 0, width: side, height: side)) ?? image
      }
      try input.verify()
      return Result(image: image, original: size, detail: detail, long: long, sections: useSections)
    }
  }

  func section(_ input: ShelfImageInput, pixels: CGRect) throws -> CGImage {
    try Task.checkCancellation()
    guard let source = try PNGStripSource(rgbCapture: input), pixels == pixels.integral,
      pixels.width > 0, pixels.height > 0,
      CGRect(x: 0, y: 0, width: source.width, height: source.height).contains(pixels),
      let space = CGColorSpace(name: source.previewProfile.name)
    else { throw ShelfImages.Failure.sourceChanged }
    let pixelLimit = 2_500_000
    if pixels.width * pixels.height > CGFloat(pixelLimit) {
      let image = try PNGStripThumbnail.section(source, in: pixels, limit: pixelLimit)
      try input.verify()
      return image
    }
    let x = Int(pixels.minX), y = Int(pixels.minY)
    let w = Int(pixels.width), h = Int(pixels.height)
    let image = try source.preview(width: w, height: h, alpha: .last, space: space) { emit in
      var line = 0
      // Read through IEND and recheck the source revision, even for a section
      // at the very top. Never display pixels from a partially verified file.
      try source.readRows(convertedTo: source.previewProfile) { bytes in
        defer { line += 1 }
        guard (y..<(y + h)).contains(line) else { return }
        try emit(UnsafeRawBufferPointer(rebasing: bytes[(4 * x)..<(4 * (x + w))]))
      }
    }
    try input.verify()
    return image
  }
}

struct ShotBatchPanelPreview: View {
  let input: ShelfImageInput
  var thumbnail = false
  @Environment(\.displayScale) private var displayScale
  @State private var result: ShotBatchPreviewReader.Result?
  @State private var unavailable = false
  @State private var mode = ShotBatchPreviewReader.Mode.automatic
  @State private var viewport = CGSize.zero
  @State private var reduced = false
  private struct Request: Equatable {
    let mode: ShotBatchPreviewReader.Mode
    let bounds: CGSize
  }

  var body: some View {
    ZStack {
      if let result, !unavailable {
        if thumbnail {
          HStack(spacing: 4) {
            picture(result.image)
            if result.long {
              Label(result.vertical ? "长图" : "宽图",
                    systemImage: result.vertical ? "arrow.up.and.down" : "arrow.left.and.right")
                .font(.caption2).fixedSize().foregroundStyle(Color.studioDetail)
            }
          }
        } else {
          VStack(spacing: 6) {
            GeometryReader { area in
              if result.detail {
                let width = result.original.width
                let height = result.original.height
                let detail = min(result.long ? 1 : 1 / max(1, displayScale), 8192 / max(width, height))
                let zoom = max(detail, 2 * min(area.size.width / width, area.size.height / height))
                // With a tall screenshot, following a paragraph should never
                // require panning sideways after every line.
                let cross = result.vertical ? (area.size.width - 14) / width : (area.size.height - 14) / height
                let scale = result.long ? min(zoom, max(0, cross)) : zoom
                ClayScroll([.horizontal, .vertical]) {
                  Group {
                    if result.sections {
                      ShotDetailSection(input: input, result: result, viewport: area.size,
                                        reduced: $reduced, unavailable: $unavailable)
                    } else { picture(result.image) }
                  }
                  .frame(width: width * scale, height: height * scale)
                  .frame(minWidth: max(0, area.size.width - 14), minHeight: max(0, area.size.height - 14))
                }
              } else {
                picture(result.image).frame(maxWidth: .infinity, maxHeight: .infinity)
              }
            }
            HStack {
              let size = result.original
              Text("\(Int(size.width)) × \(Int(size.height)) 像素").monospacedDigit()
                .font(.caption).foregroundStyle(Color.studioDetail)
              if result.detail && result.sections && reduced {
                Text("局部缩放预览").font(.caption).foregroundStyle(Color.studioDetail)
                  .help("仅缩放当前可见区域，导出保留原尺寸")
              } else if result.detail && result.long {
                Text(result.vertical ? "上下滚动查看" : "左右滚动查看")
                  .font(.caption).foregroundStyle(Color.studioDetail)
              }
              Spacer()
              Button(result.detail ? "查看全图" : "放大查看",
                     systemImage: result.detail ? "arrow.down.right.and.arrow.up.left" : "plus.magnifyingglass") {
                mode = result.detail ? .fit : .detail
              }.buttonStyle(PanelAction()).panelHint("仅调整预览，导出尺寸不变")
            }.lineLimit(1)
          }
        }
      } else if unavailable {
        if thumbnail {
          Image(systemName: "exclamationmark.triangle").foregroundStyle(Color.clayWarning)
        } else {
          Label("图片已变化或无法读取，请重新截取", systemImage: "exclamationmark.triangle")
            .foregroundStyle(Color.clayWarning)
        }
      } else {
        Image(systemName: "photo").foregroundStyle(Color.studioDetail).accessibilityLabel("正在载入截图")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onGeometryChange(for: CGSize.self) { [displayScale, thumbnail] geometry in
      guard !thumbnail else { return .zero }
      // Quantize resize events upward. Moving between screens still refits
      // the overview, while the magnifier serves native detail separately.
      func extent(_ points: CGFloat) -> CGFloat {
        ceil(min(2048, max(64, points * displayScale)) / 64) * 64
      }
      return CGSize(width: extent(geometry.size.width), height: extent(geometry.size.height))
    } action: { size in viewport = size }
    .task(id: Request(mode: mode, bounds: thumbnail || mode == .detail ? .zero : viewport)) {
      guard thumbnail || viewport != .zero else { return }
      unavailable = false
      do {
        let loaded = try await ShotBatchPreviewReader.shared.read(
          input, mode: thumbnail ? .thumbnail : mode, fitEdge: 2048, viewport: thumbnail ? nil : viewport)
        try Task.checkCancellation()
        result = loaded
      } catch {
        if !Task.isCancelled { result = nil; unavailable = true }
      }
    }
    .onDisappear { result = nil }
  }

  private func picture(_ image: CGImage) -> some View {
    Image(decorative: image, scale: 1)
      .resizable().interpolation(.high).scaledToFit()
      .background {
        TransparencyTiles(minimumSide: thumbnail ? 4 : 9)
          .fill(.black.opacity(0.08)).background(Color.white).clipped()
      }
      .overlay(Rectangle().strokeBorder(Color.studioLine, lineWidth: 0.5))
  }
}

private struct ShotDetailSection: View {
  let input: ShelfImageInput
  let result: ShotBatchPreviewReader.Result
  let viewport: CGSize
  @Binding var reduced: Bool
  @Binding var unavailable: Bool
  @State private var request: CGRect?
  @State private var loaded: (frame: CGRect, image: CGImage)?

  // Keep a little extra material around the viewport so a small scroll
  // doesn't immediately need another read. The origin is top left throughout.
  nonisolated static func section(_ frame: CGRect, viewport: CGSize, source: CGSize) -> CGRect? {
    guard frame.width > 0, frame.height > 0 else { return nil }
    let visible = CGRect(origin: .zero, size: viewport).intersection(frame)
    guard !visible.isEmpty else { return nil }
    let sx = source.width / frame.width, sy = source.height / frame.height
    let left = max(0, floor((visible.minX - frame.minX) * sx / 64) * 64)
    let top = max(0, floor((visible.minY - frame.minY) * sy / 64) * 64)
    let right = min(source.width, ceil((visible.maxX - frame.minX) * sx / 64) * 64)
    let bottom = min(source.height, ceil((visible.maxY - frame.minY) * sy / 64) * 64)
    return CGRect(x: left, y: top, width: right - left, height: bottom - top)
  }

  var body: some View {
    GeometryReader { proxy in
      let sx = proxy.size.width / result.original.width, sy = proxy.size.height / result.original.height
      ZStack(alignment: .topLeading) {
        TransparencyTiles(minimumSide: 9).fill(.black.opacity(0.08)).background(Color.white)
        if let loaded, loaded.frame == request {
          Image(decorative: loaded.image, scale: 1)
            .resizable().interpolation(.high)
            .frame(width: loaded.frame.width * sx, height: loaded.frame.height * sy)
            .offset(x: loaded.frame.minX * sx, y: loaded.frame.minY * sy)
        } else {
          Image(decorative: result.image, scale: 1).resizable().interpolation(.high)
        }
      }
      .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
      .clipped()
      .overlay(Rectangle().strokeBorder(Color.studioLine, lineWidth: 0.5))
    }
    .onGeometryChange(for: CGRect?.self) { proxy in
      Self.section(proxy.frame(in: .scrollView), viewport: viewport, source: result.original)
    } action: { next in request = next }
    .task(id: request) {
      // A window resize can refresh the overview while this exact section
      // stays visible. The hint belongs to the section, not the overview.
      loaded = nil
      reduced = false
      guard let request else { return }
      do {
        let image = try await ShotBatchPreviewReader.shared.section(input, pixels: request)
        try Task.checkCancellation()
        reduced = CGFloat(image.width) < request.width || CGFloat(image.height) < request.height
        loaded = (request, image)
      } catch {
        if !Task.isCancelled { unavailable = true }
      }
    }
  }
}
