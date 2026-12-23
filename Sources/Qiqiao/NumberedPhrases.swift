// Names of windows, reports and copied records often differ only by a
// sequence number. Keep the complete phrase for the first system transform
// so polyphonic words and spacing on both sides of the digits are preserved.
// Never share this cache between histories or window switcher sessions.
struct NumberedPhrases {
  private struct Key: Hashable {
    let prefix: String
    let suffix: String
  }
  private var forms: [Key: Key] = [:]

  private static func digits(in text: String) -> Range<String.Index>? {
    let bytes = text.utf8
    guard let start = bytes.firstIndex(where: { $0 &- 48 < 10 }) else { return nil }
    let end = bytes[start...].firstIndex(where: { $0 &- 48 >= 10 }) ?? bytes.endIndex
    return start..<end
  }

  mutating func transform(_ text: String, using convert: (String) -> String?) -> String? {
    // Other scripts, combining marks and full-width digits can affect
    // normalization at the boundary. Always ask the system for those.
    guard text.utf8.count <= 512, let number = Self.digits(in: text),
      text.unicodeScalars.allSatisfy({ $0.isASCII || (0x4e00...0x9fff).contains($0.value) })
    else { return convert(text) }
    let key = Key(prefix: String(text[..<number.lowerBound]), suffix: String(text[number.upperBound...]))
    if let pattern = forms[key] {
      return pattern.prefix + text[number] + pattern.suffix
    }
    guard let result = convert(text) else { return nil }
    if forms.count < 128, result.utf8.count <= 1024, let range = Self.digits(in: result),
      result[range] == text[number] {
      forms[key] = Key(prefix: String(result[..<range.lowerBound]), suffix: String(result[range.upperBound...]))
    }
    return result
  }
}
