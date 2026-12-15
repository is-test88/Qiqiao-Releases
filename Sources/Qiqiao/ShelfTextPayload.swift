import AppKit

enum ShelfTextSource: Sendable {
  case text(String), utf8(Data), rtf(Data)

  fileprivate var byteCount: Int {
    switch self {
    case .text(let value): value.utf8.count
    case .utf8(let bytes), .rtf(let bytes): bytes.count
    }
  }
}

struct ShelfTextPayload: Sendable, Equatable {
  let text: String
  let rtf: Data?

  private static let itemLimit = 1024 * 1024
  private static let totalLimit = 8 * itemLimit

  private enum Failure: String, LocalizedError {
    case count = "请选择 1 至 32 项文字"
    case size = "每项最多 1 MiB，输入总量和合并结果分别不得超过 8 MiB"
    case text = "请使用包含可见文字的 UTF-8 文本，移除二进制内容或无效字符"
    case rich = "无法读取这份 RTF，请移除附件、对象或隐藏内容后再试"
    case export = "无法生成富文本，请尝试合并为纯文本"
    var errorDescription: String? { rawValue }
  }

  static func make(_ inputs: [ShelfTextSource], plain: Bool) throws -> Self {
    try Task.checkCancellation()
    guard (1...32).contains(inputs.count) else { throw Failure.count }
    var total = 0
    for input in inputs {
      let size = input.byteCount
      guard size <= itemLimit else { throw Failure.size }
      total += size
      guard total <= totalLimit else { throw Failure.size }
    }

    let rich = plain ? nil : NSMutableAttributedString(string: "")
    var text = ""
    var outputBytes = 0
    for input in inputs {
      try Task.checkCancellation()
      try autoreleasepool {
        let value: String
        var attributed: NSAttributedString?
        switch input {
        case .text(let string):
          value = withoutBOM(string)
        case .utf8(let data):
          guard let string = String(data: data, encoding: .utf8) else { throw Failure.text }
          value = withoutBOM(string)
        case .rtf(let data):
          try checkRTF(data)
          guard let parsed = NSAttributedString(rtf: data, documentAttributes: nil),
            !parsed.containsAttachments(in: NSRange(location: 0, length: parsed.length))
          else { throw Failure.rich }
          value = parsed.string
          attributed = parsed
        }
        outputBytes += value.utf8.count + (text.isEmpty ? 0 : 1)
        guard outputBytes <= totalLimit else { throw Failure.size }
        try validate(value)
        if !text.isEmpty {
          text.append("\n")
          rich?.append(NSAttributedString(string: "\n"))
        }
        text.append(value)
        if let rich {
          let fragment = NSMutableAttributedString(string: value)
          if let attributed { try applyStyles(from: attributed, to: fragment) }
          rich.append(fragment)
        }
      }
    }
    try Task.checkCancellation()
    guard let rich else { return Self(text: text, rtf: nil) }
    guard let data = rich.rtf(from: NSRange(location: 0, length: rich.length), documentAttributes: [:])
    else { throw Failure.export }
    guard data.count <= totalLimit else { throw Failure.size }
    try Task.checkCancellation()
    return Self(text: text, rtf: data)
  }

  private static func withoutBOM(_ string: String) -> String {
    guard string.unicodeScalars.first?.value == 0xFEFF else { return string }
    return String(string.unicodeScalars.dropFirst())
  }

  private static func validate(_ string: String) throws {
    var visible = false
    for scalar in string.unicodeScalars {
      switch scalar.value {
      case 9, 10, 13: continue
      case 0...31, 127...159, 0xFFFC, 0xFFFD: throw Failure.text
      default: break
      }
      let properties = scalar.properties
      guard !properties.isNoncharacterCodePoint else { throw Failure.text }
      if !properties.isWhitespace && !properties.isDefaultIgnorableCodePoint { visible = true }
    }
    guard visible else { throw Failure.text }
  }

  // Reject non-text destinations before AppKit sees the bytes. A reader may silently
  // drop embedded objects, leaving no attachment attribute to detect afterwards.
  private static func checkRTF(_ data: Data) throws {
    let bytes = Array(data)
    guard bytes.starts(with: #"{\rtf1"#.utf8), bytes.count > 6, !(48...57).contains(bytes[6]),
      !bytes.contains(0)
    else { throw Failure.rich }
    var depth = 0
    var i = 0
    while i < bytes.count {
      let byte = bytes[i]
      i += 1
      if depth == 0 && i > 1 {
        guard [9, 10, 13, 32].contains(byte) else { throw Failure.rich }
        continue
      }
      switch byte {
      case 0...8, 11, 12, 14...31, 127: throw Failure.rich
      case 123: // {
        depth += 1
        guard depth <= 128 else { throw Failure.rich }
      case 125: // }
        depth -= 1
      case 92: // Escaped punctuation or control word
        guard i < bytes.count else { throw Failure.rich }
        let start = i
        while i < bytes.count && ((65...90).contains(bytes[i]) || (97...122).contains(bytes[i])) {
          i += 1
        }
        if start == i {
          if bytes[i] == 39 { // Escaped hexadecimal byte
            guard i + 2 < bytes.count,
              let value = UInt8(String(decoding: bytes[(i + 1)...(i + 2)], as: UTF8.self), radix: 16),
              value != 0 else { throw Failure.rich }
            i += 3
          } else {
            i += 1
          }
          continue
        }
        guard i - start <= 32 else { throw Failure.rich }
        let word = String(decoding: bytes[start..<i], as: UTF8.self).lowercased()
        switch word {
        case "bin", "pict", "shppict", "nonshppict", "nextgraphic", "attachment",
             "nextattachment", "filetbl", "fontemb", "fontfile", "datafield",
             "htmltag", "fromhtml", "webhidden", "deleted", "private":
          throw Failure.rich
        case "v":
          guard i < bytes.count, bytes[i] == 48 else { throw Failure.rich }
        default:
          guard !word.hasPrefix("obj") else { throw Failure.rich }
        }
      default: break
      }
    }
    guard depth == 0 else { throw Failure.rich }
  }

  // Rebuild runs on a fresh string. Never pass through document metadata, link
  // destinations, tooltips, file wrappers or arbitrary attributed-string values.
  private static func applyStyles(from source: NSAttributedString, to target: NSMutableAttributedString) throws {
    var offset = 0
    while offset < source.length {
      try Task.checkCancellation()
      var range = NSRange()
      let attributes = source.attributes(at: offset, effectiveRange: &range)
      var safe: [NSAttributedString.Key: Any] = [:]
      if let font = attributes[.font] as? NSFont, font.pointSize.isFinite, font.pointSize > 0 {
        safe[.font] = NSFont(name: font.fontName, size: font.pointSize)
      }
      for key in [NSAttributedString.Key.foregroundColor, .backgroundColor, .underlineColor, .strikethroughColor] {
        guard let color = attributes[key] as? NSColor, let rgb = color.usingColorSpace(.sRGB) else { continue }
        safe[key] = NSColor(srgbRed: rgb.redComponent, green: rgb.greenComponent,
          blue: rgb.blueComponent, alpha: 1)
      }
      for key in [NSAttributedString.Key.underlineStyle, .strikethroughStyle] {
        if let style = attributes[key] as? NSNumber, style.intValue != 0 {
          safe[key] = NSUnderlineStyle.single.rawValue
        }
      }
      if let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle {
        let clean = NSMutableParagraphStyle()
        clean.alignment = paragraph.alignment
        let original = paragraph.mutableCopy() as! NSMutableParagraphStyle
        for key in [\NSMutableParagraphStyle.firstLineHeadIndent, \.headIndent, \.tailIndent,
          \.lineSpacing, \.paragraphSpacing, \.paragraphSpacingBefore] {
          let value = original[keyPath: key]
          if value.isFinite, abs(value) <= 512 { clean[keyPath: key] = value }
        }
        safe[.paragraphStyle] = clean
      }
      target.setAttributes(safe, range: range)
      offset = NSMaxRange(range)
    }
  }
}
