import AppKit

struct ClipFiles: Sendable {
  struct Entry: Identifiable, Sendable {
    // The original part index distinguishes duplicates and survives mixed text/file copies.
    let id: Int
    let url: URL?

    var label: String {
      guard let url else { return "\(id + 1)  找不到文件" }
      let parent = (url.path as NSString).deletingLastPathComponent
      let context = parent.count > 50 ? "…" + parent.suffix(50) : parent
      return "\(id + 1)  \(url.lastPathComponent)（\(context)）"
        .components(separatedBy: .controlCharacters).joined(separator: " ")
    }
  }

  let entries: [Entry]

  init(_ item: Clip) {
    guard item.compactText == nil else { entries = []; return }
    entries = item.parts.enumerated().compactMap { index, part in
      guard let data = part[NSPasteboard.PasteboardType.fileURL.rawValue] else { return nil }
      return Entry(id: index, url: Self.localFile(data))
    }
  }

  private static func localFile(_ data: Data) -> URL? {
    guard data.count <= 16 * 1024, let string = String(data: data, encoding: .utf8),
      let url = URL(string: string, encodingInvalidCharacters: false), url.isFileURL,
      url.host == nil || url.host == "" || url.host?.lowercased() == "localhost",
      url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil
    else { return nil }
    let encoded = url.path(percentEncoded: true)
    guard encoded.hasPrefix("/"), !encoded.hasPrefix("//"),
      !encoded.lowercased().contains("%2f"),
      let path = encoded.removingPercentEncoding, !path.utf8.contains(0),
      !path.hasPrefix("/.file/id="),
      !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
    else { return nil }
    return url
  }

  enum Selection: Equatable, Sendable {
    case ready([URL])
    case unavailable(String)
  }

  // Do not probe network mounts or sandbox access while constructing a context menu.
  @concurrent func selection(only index: Int? = nil) async -> Selection {
    let requested = entries.filter { index == nil || $0.id == index }
    guard !requested.isEmpty else { return .unavailable("没有可在访达中显示的文件") }
    var urls: [URL] = []
    var unavailable: [Int] = []
    for entry in requested {
      if let url = entry.url, FileManager.default.isReadableFile(atPath: url.path) {
        urls.append(url)
      } else {
        unavailable.append(entry.id + 1)
      }
    }
    guard !urls.isEmpty else {
      return .unavailable("文件已移动或无法读取，请在访达中重新复制")
    }
    if !unavailable.isEmpty {
      let indices = unavailable.prefix(3).map(String.init).joined(separator: "、")
      let suffix = unavailable.count > 3 ? "等" : ""
      return .unavailable("第 \(indices)\(suffix) 项无法读取，请在「在访达显示」中单独选择文件")
    }
    return .ready(urls)
  }
}
