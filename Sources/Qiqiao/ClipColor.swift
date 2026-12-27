import AppKit

enum ClipColor {
  private typealias Tag = NSPasteboard.PasteboardType
  static func detect(_ item: Clip) -> EditorColor? {
    guard item.compactText == nil, item.parts.count == 1, let part = item.parts.first else { return nil }
    return detect(part)
  }

  static func detect(_ part: Clip.Part) -> EditorColor? {
    // A malformed native part must never fall back to its text representation.
    if let rgba = part[Clip.nativeColorTag] {
      guard Clip.validColorPart(part) else { return nil }
      let bytes = Array(rgba)
      return EditorColor(
        red: Int(bytes[0]), green: Int(bytes[1]), blue: Int(bytes[2]), alpha: Int(bytes[3]))
    }
    guard let data = part[Tag.string.rawValue], data.count <= 128,
      part.keys.allSatisfy({
        [Tag.string.rawValue, Tag.html.rawValue, Tag.rtf.rawValue].contains($0)
      }),
      let string = String(data: data, encoding: .utf8)
    else { return nil }
    return parse(string)
  }

  // Only a complete CSS literal qualifies. Bare decimal or hex identifiers remain text.
  static func parse(_ text: String) -> EditorColor? {
    guard text.utf8.count <= 128 else { return nil }
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if value.first == "#" {
      let digits = value.dropFirst()
      guard [3, 4, 6, 8].contains(digits.count),
        digits.allSatisfy({ $0.isASCII && $0.isHexDigit })
      else { return nil }
      var hex = digits.count < 5 ? digits.map { "\($0)\($0)" }.joined() : String(digits)
      if hex.count == 6 { hex += "ff" }
      guard let bits = UInt32(hex, radix: 16) else { return nil }
      return EditorColor(
        red: Int(bits >> 24), green: Int(bits >> 16 & 255),
        blue: Int(bits >> 8 & 255), alpha: Int(bits & 255))
    }
    guard value.last == ")", let start = value.firstIndex(of: "("),
      ["rgb", "rgba"].contains(String(value[..<start]))
    else { return nil }
    let body = value[value.index(after: start)...].dropLast()
    var fields: [String]
    if body.contains(",") {
      fields = body.components(separatedBy: ",").map {
        $0.trimmingCharacters(in: .whitespacesAndNewlines)
      }
      guard fields.count == (value.hasPrefix("rgba(") ? 4 : 3),
        fields.prefix(3).allSatisfy({ $0.hasSuffix("%") == fields[0].hasSuffix("%") })
      else { return nil }
    } else {
      let components = body.components(separatedBy: "/")
      guard components.count <= 2 else { return nil }
      fields = components[0].split(whereSeparator: \.isWhitespace).map(String.init)
      guard fields.count == 3 else { return nil }
      if components.count == 2 {
        fields.append(components[1].trimmingCharacters(in: .whitespacesAndNewlines))
      }
    }
    var bytes: [Int] = []
    for (index, field) in fields.enumerated() {
      let percent = field.hasSuffix("%")
      let number = percent ? String(field.dropLast()) : field
      let maximum = percent ? 100.0 : (index == 3 ? 1.0 : 255.0)
      guard number.last != ".", number.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
        let n = Double(number), (0...maximum).contains(n)
      else { return nil }
      bytes.append(Int((n * 255 / maximum).rounded()))
    }
    return EditorColor(
      red: bytes[0], green: bytes[1], blue: bytes[2], alpha: bytes.count == 4 ? bytes[3] : 255)
  }

  enum Channel: String, CaseIterable {
    case red = "红", green = "绿", blue = "蓝", alpha = "不透明度"
    func read(_ color: EditorColor) -> Int {
      switch self {
      case .red: color.red
      case .green: color.green
      case .blue: color.blue
      case .alpha: color.alpha
      }
    }
    func setting(_ value: Int, in color: EditorColor) -> EditorColor {
      let byte = min(255, max(0, value))
      return EditorColor(
        red: self == .red ? byte : color.red,
        green: self == .green ? byte : color.green, blue: self == .blue ? byte : color.blue,
        alpha: self == .alpha ? byte : color.alpha)
    }
  }
}
