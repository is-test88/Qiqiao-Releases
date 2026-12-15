import AppKit

// Only walk markup locally. Use the plain pasteboard representation as a fidelity check.
final class PickerHTML: NSObject, XMLParserDelegate {
  private struct Style {
    var bold = false
    var italic = false
    var underline = false
    var strike = false
  }
  private var stack = [Style()]
  private var runs: [(String, Style)] = []
  private var lineBreak = false
  private var ignoring = 0

  static func rtf(_ bytes: Data, plain: Data?) throws -> Data {
    guard bytes.count <= 1_048_576, var source = String(data: bytes, encoding: .utf8),
      !source.localizedCaseInsensitiveContains("<!ENTITY") else { throw CocoaError(.fileReadCorruptFile) }
    source = source.replacingOccurrences(of: "(?i)<!doctype\\s+html\\s*>", with: "", options: .regularExpression)
      .replacingOccurrences(of: "(?i)<br\\s*>", with: "<br/>", options: .regularExpression)
      .replacingOccurrences(of: "&nbsp;", with: "&#160;")
    guard !source.localizedCaseInsensitiveContains("<!DOCTYPE"), !source.contains("<![CDATA[") else { throw CocoaError(.fileReadCorruptFile) }
    let reader = PickerHTML()
    let parser = XMLParser(data: Data(("<root>" + source + "</root>").utf8))
    parser.shouldResolveExternalEntities = false
    parser.externalEntityResolvingPolicy = .never
    parser.delegate = reader
    guard parser.parse(), !reader.runs.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
    let result = NSMutableAttributedString(string: "")
    for (text, style) in reader.runs {
      try Task.checkCancellation()
      var traits: NSFontDescriptor.SymbolicTraits = []
      if style.bold { traits.insert(.bold) }
      if style.italic { traits.insert(.italic) }
      let base = NSFont.systemFont(ofSize: 14)
      let font = NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(traits), size: 14) ?? base
      var attributes: [NSAttributedString.Key: Any] = [.font: font]
      if style.underline { attributes[.underlineStyle] = 1 }
      if style.strike { attributes[.strikethroughStyle] = 1 }
      result.append(NSAttributedString(string: text, attributes: attributes))
    }
    if let plain, result.string != String(data: plain, encoding: .utf8) { throw CocoaError(.fileReadCorruptFile) }
    guard let data = result.rtf(from: NSRange(location: 0, length: result.length), documentAttributes: [:])
    else { throw CocoaError(.fileReadCorruptFile) }
    return data
  }

  func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
    qualifiedName: String?, attributes: [String: String]) {
    guard !Task.isCancelled, stack.count < 64 else { parser.abortParsing(); return }
    var style = stack.last ?? Style()
    let tag = elementName.lowercased()
    if ignoring > 0 || ["script", "style", "head", "template"].contains(tag) || attributes["hidden"] != nil {
      ignoring += 1
    } else {
      switch tag {
      case "b", "strong": style.bold = true
      case "i", "em": style.italic = true
      case "u": style.underline = true
      case "s", "strike", "del": style.strike = true
      case "br": lineBreak = false; self.parser(parser, foundCharacters: "\n")
      case "div", "p": lineBreak = !runs.isEmpty
      default: break
      }
      for declaration in (attributes["style"] ?? "").lowercased().split(separator: ";") {
        switch declaration.filter({ !$0.isWhitespace }) {
        case "font-weight:bold", "font-weight:700": style.bold = true
        case "font-style:italic": style.italic = true
        case "text-decoration:underline": style.underline = true
        case "text-decoration:line-through": style.strike = true
        default: break
        }
      }
    }
    stack.append(style)
  }

  func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
    stack.removeLast()
    if ignoring > 0 { ignoring -= 1 }
    else if ["div", "p"].contains(elementName.lowercased()) { lineBreak = !runs.isEmpty }
  }

  func parser(_ parser: XMLParser, foundCharacters string: String) {
    guard ignoring == 0 else { return }
    guard !Task.isCancelled, runs.count < 8192 else { parser.abortParsing(); return }
    runs.append(((lineBreak ? "\n" : "") + string, stack.last ?? Style()))
    lineBreak = false
  }
}
