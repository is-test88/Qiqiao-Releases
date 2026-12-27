import AppKit

private struct ClipRelink {
  enum Failure: LocalizedError {
    case range, destination, unused, capacity

    var errorDescription: String? {
      switch self {
      case .range: "导入范围已变化，请重新预览"
      case .destination: "附件路径无效，请重新选择本机保存位置"
      case .unused: "部分附件与本次导入的文件引用不匹配，请重新预览"
      case .capacity: "更新附件路径后记录超过容量限制，请选择更短的保存路径"
      }
    }
  }

  let oldURL: String
  let oldPath: String
  let newURL: Data
  let newPath: Data

  init(_ key: Data, _ destination: URL) throws {
    guard let text = String(data: key, encoding: .utf8),
      let original = URL(string: text, encodingInvalidCharacters: false), original.isFileURL,
      destination.isFileURL, destination.absoluteString.utf8.count <= 16 * 1024
    else { throw Failure.destination }
    oldURL = text
    oldPath = original.path
    newURL = Data(destination.absoluteString.utf8)
    newPath = Data(destination.path.utf8)
  }

  // Only replace exact path representations, never a path embedded in the user's own text.
  func title(_ title: String, count: Int) -> String {
    // Match the stored title from older releases without interpreting user text.
    let prefix = Clip.titlePrefix(count: count)
    let prefixes = count > 1 ? [prefix, "\(count) 项 · "] : [prefix]
    for (old, new) in [(oldURL, newURL), (oldPath, newPath)] {
      if prefixes.contains(where: { title == $0 + String(old.prefix(180)) || title == $0 + old }) {
        return prefix + String(String(decoding: new, as: UTF8.self).prefix(180))
      }
      if count > 1 && title == old {
        return String(String(decoding: new, as: UTF8.self).prefix(180))
      }
    }
    return title
  }
}

extension History {
  func relinkingImportedFiles(_ destinations: [Data: URL], after existingCount: Int) throws
    -> History
  {
    typealias Tag = NSPasteboard.PasteboardType
    guard (0...entries.count).contains(existingCount) else { throw ClipRelink.Failure.range }
    try ClipArchive(entries: entries, boards: boards).validate()
    guard !destinations.isEmpty else { return self }
    var next = self
    var matched = Set<Data>()
    var remaining = Self.byteLimit - entries.prefix(existingCount).reduce(0) { $0 + $1.size }
    for i in existingCount..<entries.count {
      try Task.checkCancellation()
      let item = entries[i]
      var parts = item.parts
      var title = item.title
      var size = 0
      var changed = false
      for index in parts.indices {
        var part = parts[index]
        if let key = part[Tag.fileURL.rawValue], let destination = destinations[key] {
          let link = try ClipRelink(key, destination)
          part[Tag.fileURL.rawValue] = link.newURL
          if part[Tag.URL.rawValue] == key { part[Tag.URL.rawValue] = link.newURL }
          if let text = part[Tag.string.rawValue] {
            if text == key {
              part[Tag.string.rawValue] = link.newURL
            } else if text.elementsEqual(link.oldPath.utf8) {
              part[Tag.string.rawValue] = link.newPath
            }
          }
          if index == 0 { title = link.title(title, count: parts.count) }
          matched.insert(key)
          parts[index] = part
          changed = true
        }
        size += part.values.reduce(0) { $0 + $1.count }
        guard size <= min(16 * 1024 * 1024, remaining) else { throw ClipRelink.Failure.capacity }
      }
      remaining -= size
      if changed { next.entries[i] = item.replacing(parts: parts, title: title, size: size) }
    }
    guard matched.count == destinations.count else { throw ClipRelink.Failure.unused }
    try ClipArchive(entries: next.entries, boards: next.boards).validate()
    return next
  }
}
