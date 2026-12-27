import AppKit

struct ClipDraft: Identifiable {
  enum Action: String {
    case trim = "去首尾空白"
    case singleLine = "合并空白为单行"
    case upper = "转为大写"
    case lower = "转为小写"
    case removeQuery = "移除查询参数"
    case removeFragment = "移除页内定位"
  }

  let id: UUID
  let isLink: Bool
  private let nativeColor: Bool
  let startedAsColor: Bool
  private var editsColor: Bool
  var isColor: Bool {
    get { editsColor && (!nativeColor || color != nil) }
    set { editsColor = newValue }
  }
  var colorNotice: String? {
    guard nativeColor else { return nil }
    return isColor ? "同时复制原生颜色和 HEX 文本" : "已改为纯文本，不再复制原生颜色"
  }
  var color: EditorColor? { editsColor ? ClipColor.parse(text) : nil }
  var colorFormat: EditorColor.Format {
    text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#") ? .hex : .rgb
  }
  mutating func formatColor(_ format: EditorColor.Format) {
    if let color { replace(color.text(format)) }
  }
  private let original: String
  private(set) var text: String
  private var previous: [String] = []

  private typealias Tag = NSPasteboard.PasteboardType
  private static let supported = Set(
    [Tag.string, .URL, .html, .rtf].map(\.rawValue) + [Clip.nativeColorTag])
  static func supports(_ item: Clip) -> Bool {
    item.compactText != nil || ClipDraft(item) != nil
  }
  init?(_ item: Clip) {
    guard item.partCount == 1, let part = item.parts.first,
      part.keys.allSatisfy(Self.supported.contains), Clip.validColorPart(part),
      let data = part[Tag.URL.rawValue] ?? part[Tag.string.rawValue],
      let value = String(data: data, encoding: .utf8)
    else { return nil }
    isLink = Self.webLink(value)
    nativeColor = part[Clip.nativeColorTag] != nil
    startedAsColor = ClipColor.detect(item) != nil
    editsColor = startedAsColor
    guard isLink || part[Tag.URL.rawValue] == nil else { return nil }
    id = item.id
    original = value
    text = value
  }
  private static func webLink(_ value: String) -> Bool {
    let prefix = value.prefix(8).lowercased()
    guard prefix.hasPrefix("http://") || prefix == "https://",
      value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
      let url = URL(string: value), let host = url.host, !host.isEmpty
    else { return false }
    return true
  }

  var canUndo: Bool { !previous.isEmpty }
  var changed: Bool { !text.utf8.elementsEqual(original.utf8) }
  var actions: [Action] {
    isLink ? [.trim, .removeQuery, .removeFragment] : [.trim, .singleLine, .upper, .lower]
  }
  mutating func replace(_ value: String) {
    guard !value.utf8.elementsEqual(text.utf8) else { return }
    previous.append(text)
    // Bound snapshots even when pasting a long document into the editor.
    while previous.count > 1
      && (previous.count > 40 || previous.reduce(0) { $0 + $1.utf8.count } > 4 * 1024 * 1024)
    {
      previous.removeFirst()
    }
    text = value
  }
  mutating func undo() {
    if let value = previous.popLast() { text = value }
  }
  mutating func reset() { replace(original) }
  mutating func apply(_ action: Action) {
    guard actions.contains(action) else { return }
    switch action {
    case .trim: replace(text.trimmingCharacters(in: .whitespacesAndNewlines))
    case .singleLine: replace(text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
    case .upper: replace(text.uppercased())
    case .lower: replace(text.lowercased())
    case .removeQuery:
      let end = text.firstIndex(of: "#") ?? text.endIndex
      if let start = text[..<end].firstIndex(of: "?") {
        replace(String(text[..<start]) + text[end...])
      }
    case .removeFragment: replace(String(text.prefix { $0 != "#" }))
    }
  }

  var issue: String? {
    if text.isEmpty { return "请输入内容" }
    if isColor && color == nil { return "请输入 #HEX、rgb() 或 rgba() 颜色值" }
    if isLink && !Self.webLink(text) { return "请输入完整的 http 或 https 网址" }
    return nil
  }
  var output: Clip? {
    guard issue == nil else { return nil }
    if nativeColor, let color {
      let bytes = Data([color.red, color.green, color.blue, color.alpha].map { UInt8($0) })
      guard let part = Clip.nativeColorPart(bytes) else { return nil }
      return Clip(
        parts: [part], title: color.text(.hex), source: "七巧",
        size: part.values.reduce(0) { $0 + $1.count })
    }
    let data = Data(text.utf8)
    var part = [Tag.string.rawValue: data]
    if isLink { part[Tag.URL.rawValue] = data }
    return Clip(
      parts: [part], title: String(text.prefix(180)), source: "七巧",
      size: data.count * part.count)
  }
}
