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

struct FeedbackImages: View {
  @Bindable var composer: IssueComposer
  @State private var preview: Data?
  @State private var picking = false
  private var full: Bool { composer.draft.images.count >= FeedbackImage.limit }

  private func add(_ load: @escaping @Sendable () -> [Data?]) {
    guard !composer.loadingImages, !composer.sending, !full else { return }
    composer.loadingImages = true
    composer.error = nil
    Task {
      let results = await Task.detached(priority: .userInitiated, operation: load).value
      defer { composer.loadingImages = false }
      for case let data? in results where !full { composer.draft.images.append(data) }
      if results.contains(where: { $0 == nil }) {
        composer.error = "有图片无法读取，请选择 32 MB 以内的截图。"
      }
    }
  }

  private func paste() {
    let board = NSPasteboard.general
    if let data = board.data(forType: .png) ?? board.data(forType: .tiff) {
      add { [FeedbackImage.jpeg(data)] }
    } else {
      composer.error = "剪贴板里没有图片，请先复制截图。"
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Button { picking = true } label: { Label("添加截图", systemImage: "photo.badge.plus") }
        Button("粘贴图片") { paste() }
        if composer.loadingImages { ProgressView().controlSize(.small) }
        Spacer()
        Text("选填 · \(composer.draft.images.count)/3").font(.caption).foregroundStyle(.secondary)
      }
      .disabled(full || composer.loadingImages)
      if !composer.draft.images.isEmpty {
        HStack(spacing: 14) {
          ForEach(Array(composer.draft.images.enumerated()), id: \.offset) { index, data in
            if let image = NSImage(data: data) {
              Button { preview = data } label: {
                Image(nsImage: image).resizable().scaledToFit().frame(width: 104, height: 58)
                  .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
              }.buttonStyle(.plain).accessibilityLabel("预览截图 \(index + 1)")
                .overlay(alignment: .topTrailing) {
                  Button {
                    composer.draft.images.remove(at: index)
                    composer.error = nil
                  } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3)
                      .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.75))
                  }.buttonStyle(.plain).accessibilityLabel("移除截图 \(index + 1)")
                }
            }
          }
        }
      }
    }
    .fileImporter(isPresented: $picking, allowedContentTypes: [.png, .jpeg, .heic, .tiff, .webP],
                  allowsMultipleSelection: true) { result in
      guard case let .success(urls) = result else { return }
      guard urls.count <= FeedbackImage.limit - composer.draft.images.count else {
        composer.error = "一条反馈最多附 3 张截图，请重新选择。"
        return
      }
      add { urls.map(FeedbackImage.read) }
    }
    .sheet(isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview = nil } })) {
      if let preview, let image = NSImage(data: preview) {
        VStack {
          Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 720, maxHeight: 440)
          Button("关闭预览") { self.preview = nil }.keyboardShortcut(.cancelAction)
        }.padding()
      }
    }
  }
}
