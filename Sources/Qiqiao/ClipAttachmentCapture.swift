import AppKit

enum ClipAttachmentCapture {
  private enum Failure: String, LocalizedError {
    case unrelated = "所选文件不在本次导出范围内，请只选择记录中引用的原文件"
    case limit = "一次最多选择 256 个附件，内容合计不超过 16 MiB"
    var errorDescription: String? { rawValue }
  }

  // String equality folds canonically equivalent Unicode. Compare decoded path
  // bytes instead, without probing either path or resolving aliases.
  private static func pathKey(_ url: URL) -> Data? {
    guard url.isFileURL, !url.hasDirectoryPath, url.baseURL == nil,
      url.host?.isEmpty != false || url.host?.lowercased() == "localhost",
      url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil
    else { return nil }
    let encoded = url.path(percentEncoded: true)
    guard encoded.hasPrefix("/"), !encoded.hasPrefix("//"), !encoded.lowercased().contains("%2f"),
      let path = encoded.removingPercentEncoding, !path.utf8.contains(0),
      !path.hasPrefix("/.file/id="), path.utf8.elementsEqual(url.path.utf8),
      !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
    else { return nil }
    return Data(path.utf8)
  }

  static func capture(_ archive: ClipArchive, selected: [URL]) throws -> [ClipAttachment] {
    try Task.checkCancellation()
    guard !selected.isEmpty else { return [] }
    guard selected.count <= 256 else { throw Failure.limit }
    var grants = [Data: URL]()
    for url in selected {
      guard let path = pathKey(url) else { throw Failure.unrelated }
      grants[path] = url
    }

    // Match the entire selection before opening any security scope. Only the
    // picker URLs may be read. Never use an archive URL as a filesystem grant.
    var seen = Set<Data>()
    var matches = [(path: Data, reference: Data)]()
    var counts = [Data: Int]()
    for clip in archive.entries {
      try Task.checkCancellation()
      for entry in ClipFiles(clip).entries {
        guard let url = entry.url, let path = pathKey(url), grants[path] != nil,
          let reference = clip.parts[entry.id][NSPasteboard.PasteboardType.fileURL.rawValue],
          seen.insert(reference).inserted else { continue }
        guard matches.count < 256 else { throw Failure.limit }
        matches.append((path, reference))
        counts[path, default: 0] += 1
      }
    }
    guard counts.count == grants.count else { throw Failure.unrelated }

    // Different URL encodings can point to one selected file. Read it once,
    // but charge its full size for each distinct reference stored in the archive.
    var remaining = 16 * 1024 * 1024
    var captured = [Data: Data]()
    return try matches.map { match in
      try Task.checkCancellation()
      if let bytes = captured[match.path] {
        return ClipAttachment(reference: match.reference, bytes: bytes)
      }
      guard let file = grants[match.path], let count = counts[match.path] else {
        throw Failure.unrelated
      }
      let bytes = try ClipArchiveFile.readAttachment(file, limit: remaining / count)
      remaining -= bytes.count * count
      captured[match.path] = bytes
      return ClipAttachment(reference: match.reference, bytes: bytes)
    }
  }
}
