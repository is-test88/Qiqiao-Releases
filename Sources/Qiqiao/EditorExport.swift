import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum EditorExport {
  static func accepts(_ url: URL, format: ShelfImages.Format) -> Bool {
    let ext = url.pathExtension.lowercased()
    return url.isFileURL && !url.hasDirectoryPath
      && (ext == format.suffix || (format == .jpeg && ext == "jpeg"))
  }

  static func filename(_ name: String, format: ShelfImages.Format) -> String {
    let path = name as NSString
    let known = ["png", "jpg", "jpeg", "heic"].contains(path.pathExtension.lowercased())
    let stem = known ? path.deletingPathExtension : name
    return (stem.isEmpty ? "七巧截图" : stem) + "." + format.suffix
  }

  @concurrent static func encode(
    _ image: CGImage, marks: [Mark], style: EditorCanvasStyle = EditorCanvasStyle(),
    options: ShelfImages, isScroll: Bool = false, storage: PNGScanlines.Storage = .memoryOnly
  ) async throws -> Data {
    try Task.checkCancellation()
    func checked(_ data: Data, for output: CGImage) throws -> Data {
      if isScroll {
        try ScrollDelivery.verify(data, width: output.width, height: output.height, type: options.format.type)
      }
      return data
    }
    if options.format == .png && !style.enabled {
      return try checked(await Flatten.png(image, marks: marks, isScroll: isScroll, storage: storage), for: image)
    }
    let base: CGImage
    if marks.isEmpty && !style.enabled {
      base = image
    } else {
      guard let flattened = Flatten.image(image, marks: marks) else {
        throw CocoaError(.fileWriteUnknown)
      }
      guard let styled = style.render(flattened) else {
        throw CocoaError(.fileWriteUnknown)
      }
      if options.format == .png {
        return try checked(Flatten.encodePNG(styled), for: styled)
      }
      base = styled
    }
    guard (1...100).contains(options.quality) else { throw ShelfImages.Failure.configuration }
    // Composite and redact before any lossy compression. Never pass the original
    // source, embedded thumbnails or metadata to the destination encoder.
    guard base.height > 0, base.width > 0, base.width <= 50_000_000 / base.height,
      let space = CGColorSpace(name: CGColorSpace.sRGB),
      let opaque = CGContext(
        data: nil, width: base.width, height: base.height, bitsPerComponent: 8,
        bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { throw CocoaError(.fileWriteUnknown) }
    try Task.checkCancellation()
    let bounds = CGRect(x: 0, y: 0, width: base.width, height: base.height)
    opaque.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
    opaque.fill(bounds)
    opaque.draw(base, in: bounds)
    let buffer = NSMutableData()
    guard let output = opaque.makeImage(),
      let destination = CGImageDestinationCreateWithData(
        buffer, options.format.type.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    let properties: [CFString: Any] = [
      kCGImageDestinationLossyCompressionQuality: Double(options.quality) / 100,
      kCGImageDestinationEmbedThumbnail: false,
    ]
    CGImageDestinationAddImage(destination, output, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    return try checked(buffer as Data, for: base)
  }
}

@MainActor @Observable final class EditorExportPanel: NSObject, NSOpenSavePanelDelegate {
  private let filename = EditorFilename(
    pattern: UserDefaults.standard.string(forKey: EditorFilename.preferenceKey)
      ?? EditorFilename.standard)

  func panel(_ sender: Any, validate url: URL) throws {
    guard filename.stem != nil else {
      throw NSError(
        domain: "EditorFilename", code: 1,
        userInfo: [
          NSLocalizedDescriptionKey: "请修正文件名模板，或点“恢复默认”后再保存。"
        ])
    }
  }

  private weak var panel: NSSavePanel?
  var options = ShelfImages() {
    didSet {
      guard oldValue.format != options.format, let panel else { return }
      let name = filename.changedFormat(current: panel.nameFieldStringValue, format: options.format)
      panel.allowedContentTypes = [options.format.type]
      panel.nameFieldStringValue = name
    }
  }

  func choose() throws -> ShotSaveDestination? {
    let save = NSSavePanel()
    panel = save
    save.allowedContentTypes = [options.format.type]
    save.allowsOtherFileTypes = false
    save.isExtensionHidden = false
    save.canSelectHiddenExtension = false
    save.delegate = self
    filename.onEdit = { [weak self, weak save] force in
      guard let self, let save,
        let next = self.filename.suggestion(
          current: save.nameFieldStringValue,
          format: self.options.format, force: force)
      else { return }
      save.nameFieldStringValue = next
    }
    filename.apply()
    save.level = .modalPanel
    @Bindable var configuration = self
    let accessory = NSHostingView(
      rootView: EditorExportControls(options: $configuration.options, filename: filename))
    accessory.setFrameSize(accessory.fittingSize)
    save.accessoryView = accessory
    guard save.runModal() == .OK, let url = save.url else { return nil }
    let destination = try ShotSaveDestination(url)
    if EditorExport.accepts(url, format: options.format), filename.stem != nil {
      if filename.pattern == EditorFilename.standard {
        UserDefaults.standard.removeObject(forKey: EditorFilename.preferenceKey)
      } else {
        UserDefaults.standard.set(filename.pattern, forKey: EditorFilename.preferenceKey)
      }
    }
    return destination
  }
}

struct EditorExportControls: View {
  @Binding var options: ShelfImages
  var filename = EditorFilename()
  @Environment(\.accessibilityReduceMotion) private var reduce
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("图片格式").bold()
        ClaySegments(values: ShelfImages.Format.allCases, selection: $options.format) {
          $0.rawValue
        }.frame(width: 230).help("文字截图建议使用 PNG")
        Spacer()
        Text("保留原尺寸").font(.caption)
      }
      HStack {
        if options.format == .png {
          Text("无损保存，保留透明背景")
        } else {
          Text("压缩质量")
          ClaySegments(values: [60, 75, 85, 95, 100], selection: $options.quality) {
            "\($0)%"
          }.frame(width: 266)
          Spacer()
          Text("透明区域填白").font(.caption)
        }
      }.frame(height: 31)
      Text("标注和遮挡会合并到图片中，保存后无法还原。").font(.caption)
      Divider()
      EditorFilenameControls(filename: filename, format: options.format)
    }.padding(.horizontal, 16).frame(width: 474, height: 236)
      .background(Color.cream, in: RoundedRectangle(cornerRadius: 16))
      .foregroundStyle(Color.ink).environment(
        \.clayQuiet, reduce)
  }
}
