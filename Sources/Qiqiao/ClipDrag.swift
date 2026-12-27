import AppKit
import ImageIO

enum ClipDrag {
  enum Failure: Error, Equatable {
    case expired, protected, limit, unsupported, inaccessible
    var message: String {
      switch self {
      case .expired: "记录已过期，无法拖出"
      case .protected: "受保护的内容不能拖出"
      case .limit: "一次最多拖出 64 个子项、16 MiB"
      case .unsupported: "部分格式不可用，未拖出任何内容"
      case .inaccessible: "部分文件已移走或无读取权限，请在访达重新复制"
      }
    }
  }

  private typealias Tag = NSPasteboard.PasteboardType
  // NSPasteboardItem advertises types in registration order. Prefer original rich data.
  private static let order: [Tag] = [.fileURL, .png, .tiff, .rtf, .html, .URL, .color, .string]

  static func validate(_ clip: Clip, now: Date = Date(), checkAccess: Bool = true) throws(Failure) {
    _ = try validatedParts(clip, now: now, checkAccess: checkAccess)
  }

  private static func validatedParts(_ clip: Clip, now: Date, checkAccess: Bool) throws(Failure) -> [Clip.Part] {
    guard !clip.expired(at: now) else { throw .expired }
    guard let parts = clip.contentKey.resolved, !parts.isEmpty else { throw .unsupported }
    guard parts.count <= 64 else { throw .limit }

    // Reject the entire group before probing any referenced files or creating writers.
    var remaining = 16 * 1024 * 1024
    guard (0...remaining).contains(clip.size) else { throw .limit }
    for part in parts {
      guard Clip.safe(Array(part.keys)) else { throw .protected }
      guard !part.isEmpty, Clip.validColorPart(part) else { throw .unsupported }
      for (key, bytes) in part {
        if key == SheetBlocks.tag {
          guard part.count == 1, let sheet = SheetBlocks(bytes) else { throw .unsupported }
          guard sheet.count <= remaining else { throw .limit }
          remaining -= sheet.count
          continue
        }
        guard bytes.count <= remaining else { throw .limit }
        remaining -= bytes.count
        guard !bytes.isEmpty, key == Clip.nativeColorTag || order.contains(Tag(key))
        else { throw .unsupported }
      }
    }

    let files = ClipFiles(clip).entries
    for (index, part) in parts.enumerated() {
      if let bytes = part[Tag.string.rawValue], String(data: bytes, encoding: .utf8) == nil {
        throw .unsupported
      }
      if let bytes = part[Tag.URL.rawValue] {
        guard let text = String(data: bytes, encoding: .utf8),
          let url = URL(string: text, encodingInvalidCharacters: false), url.scheme != nil
        else { throw .unsupported }
        if url.isFileURL && files.first(where: { $0.id == index })?.url != url {
          throw .inaccessible
        }
      }
      if let bytes = part[Tag.rtf.rawValue], !bytes.starts(with: #"{\rtf"#.utf8) {
        throw .unsupported
      }
      for type in [Tag.png, .tiff] {
        guard let bytes = part[type.rawValue] else { continue }
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
          CGImageSourceGetType(source) as String? == type.rawValue,
          CGImageSourceGetCount(source) > 0, CGImageSourceGetStatus(source) == .statusComplete
        else { throw .unsupported }
      }
    }
    for entry in files {
      guard let url = entry.url else { throw .inaccessible }
      guard checkAccess else { continue }
      guard FileManager.default.isReadableFile(atPath: url.path),
        let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey]),
        info.isRegularFile == true || info.isDirectory == true
      else { throw .inaccessible }
    }
    return parts
  }

  @MainActor static func writers(for clip: Clip) -> [NSPasteboardItem] {
    guard let parts = try? validatedParts(clip, now: Date(), checkAccess: true) else { return [] }
    var items: [NSPasteboardItem] = []
    for part in parts {
      guard let item = Clip.writer(for: part, order: order) else { return [] }
      items.append(item)
    }
    return items
  }
}
