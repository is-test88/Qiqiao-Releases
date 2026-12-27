import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum FeedbackImage {
  static let limit = 3
  static let maxBytes = 800_000
  static let inputLimit = 32 * 1024 * 1024

  static func jpeg(_ data: Data) -> Data? {
    guard data.count <= inputLimit, let source = CGImageSourceCreateWithData(data as CFData, nil),
      let type = CGImageSourceGetType(source) as String?,
      [UTType.png, .jpeg, .heic, .tiff, .webP].contains(where: { $0.identifier == type })
    else { return nil }
    for side in [2048, 1440, 960] {
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: side,
      ]
      guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
      let bytes = NSMutableData()
      guard let dest = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil)
      else { return nil }
      CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
      if CGImageDestinationFinalize(dest), bytes.length <= maxBytes { return bytes as Data }
    }
    return nil
  }

  static func read(_ url: URL) -> Data? {
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    guard url.isFileURL, let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
      values.isRegularFile == true, let size = values.fileSize, size <= inputLimit,
      let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
    return jpeg(bytes)
  }
}

extension IssueComposer {
  var canAddImages: Bool {
    !loadingImages && !sending && receipt == nil && draft.images.count < FeedbackImage.limit
  }

  // The file chooser and the decoder both return asynchronously relative
  // to the draft. Never attach an earlier selection to a new report.
  func attach(to id: UUID, count: Int, load: @escaping @Sendable () -> [Data?]) async {
    guard draft.id == id, canAddImages, count > 0 else { return }
    guard count <= FeedbackImage.limit - draft.images.count else {
      error = "每条反馈最多附 \(FeedbackImage.limit) 张截图，请重新选择。"
      return
    }
    loadingImages = true
    error = nil
    defer { loadingImages = false }
    let results = await Task.detached(priority: .userInitiated, operation: load).value
    guard draft.id == id, !sending, receipt == nil, !Task.isCancelled else { return }
    for case let data? in results where draft.images.count < FeedbackImage.limit {
      draft.images.append(data)
    }
    if results.contains(where: { $0 == nil }) {
      error = "有图片无法读取，请选择 32 MB 以内的截图。"
    }
  }
}

struct FeedbackImages: View {
  @Bindable var composer: IssueComposer
  let choose: () -> Void
  let preview: (NSImage) -> Void

  private func remove(_ index: Int, data: Data) {
    guard !composer.loadingImages, !composer.sending, composer.draft.images.indices.contains(index),
          composer.draft.images[index] == data else { return }
    composer.draft.images.remove(at: index)
    composer.error = nil
  }

  private func paste() {
    let board = NSPasteboard.general
    if let data = board.data(forType: .png) ?? board.data(forType: .tiff) {
      let id = composer.draft.id
      Task { await composer.attach(to: id, count: 1) { [FeedbackImage.jpeg(data)] } }
    } else {
      composer.error = "剪贴板里没有图片，请先复制截图。"
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Button("添加截图…", action: choose)
        Button("粘贴图片") { paste() }
        if composer.loadingImages { ProgressView().controlSize(.small) }
        Spacer()
        Text("\(composer.draft.images.count)/\(FeedbackImage.limit)").font(.caption).foregroundStyle(.secondary)
          .help("截图选填，最多添加 \(FeedbackImage.limit) 张")
      }
      .disabled(!composer.canAddImages)
      if !composer.draft.images.isEmpty {
        HStack(spacing: 14) {
          ForEach(Array(composer.draft.images.enumerated()), id: \.offset) { index, data in
            if let image = NSImage(data: data) {
              Button { preview(image) } label: {
                Image(nsImage: image).resizable().scaledToFit().frame(width: 104, height: 58)
                  .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
              }.buttonStyle(.plain).help("放大查看").accessibilityLabel("预览截图 \(index + 1)")
                .overlay(alignment: .topTrailing) {
                  Button { remove(index, data: data) } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3)
                      .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.75))
                  }.buttonStyle(.plain).accessibilityLabel("移除截图 \(index + 1)")
                }
            }
          }
        }.disabled(composer.loadingImages)
      }
    }
  }
}
