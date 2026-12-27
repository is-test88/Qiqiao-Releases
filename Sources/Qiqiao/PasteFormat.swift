import AppKit

enum PasteFormat {
  case automatic, original, plain

  private static let key = "pasteAlwaysPlain.v1"
  static func load(from defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: key)
  }
  static func save(_ enabled: Bool, to defaults: UserDefaults = .standard) {
    defaults.set(enabled, forKey: key)
  }

  private static let textTypes: Set<String> = Set(
    [NSPasteboard.PasteboardType.string, .URL, .rtf, .html].map(\.rawValue))

  // A file or image can also advertise a string. Keep the entire group intact in that case.
  private func textOnly(_ part: Clip.Part) -> Bool {
    typealias Type = NSPasteboard.PasteboardType
    guard part.keys.allSatisfy(Self.textTypes.contains),
      let data = part[Type.string.rawValue] ?? part[Type.URL.rawValue], !data.isEmpty
    else { return false }
    if let url = part[Type.URL.rawValue],
      String(decoding: url.prefix(5), as: UTF8.self).lowercased() == "file:"
    {
      return false
    }
    return true
  }

  @MainActor func write(_ item: Clip, to board: NSPasteboard, alwaysPlain: Bool)
    -> (version: Int, plain: Bool)?
  {
    guard item.partCount > 0 else { return nil }
    if item.sheetBlocks != nil { return item.restoreVersion(to: board).map { ($0, true) } }
    let automaticPlain = self == .automatic && alwaysPlain
      && (item.compactText != nil || item.parts.allSatisfy(textOnly))
    if self == .plain || automaticPlain {
      if let text = item.plainText {
        return Clip.writePlain(text, to: board).map { ($0, true) }
      }
      if self == .plain { return nil }
    }
    return item.restoreVersion(to: board).map { ($0, false) }
  }
}
