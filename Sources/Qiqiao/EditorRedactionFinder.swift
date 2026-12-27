import CoreGraphics
import Foundation
import ImageIO
import Vision

struct RedactionSuggestion: Identifiable, Equatable, Sendable, Codable {
  enum Category: String, Sendable, Codable {
    case phone = "手机号"
    case email = "邮箱"
    case secret = "密钥/令牌"
    case identity = "证件/卡号"
    case credentialURL = "含凭据链接"
  }

  let id: UUID
  let category: Category
  /// Normalized rect in top-left origin coordinates (0...1), matching `Mark.points`.
  let unitRect: CGRect
  var selected: Bool

  init(id: UUID = UUID(), category: Category, unitRect: CGRect, selected: Bool = true) {
    self.id = id
    self.category = category
    self.unitRect = unitRect
    self.selected = selected
  }

  func asMark() -> Mark {
    let minX = max(0, min(1, unitRect.minX))
    let minY = max(0, min(1, unitRect.minY))
    let maxX = max(0, min(1, unitRect.maxX))
    let maxY = max(0, min(1, unitRect.maxY))
    return Mark(
      ink: .redact,
      points: [CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: maxY)],
      pigment: .black
    )
  }
}

/// User-initiated redaction area finder inside the screenshot editor (F3).
/// Runs strictly on-demand inside the editor and never filters clipboard history.
enum EditorRedactionFinder {
  private struct Pattern {
    let category: RedactionSuggestion.Category
    let regex: NSRegularExpression
  }

  private static let patterns: [Pattern] = {
    let defs: [(RedactionSuggestion.Category, String)] = [
      (.email, #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#),
      (.secret, #"\b(?:sk-[A-Za-z0-9_-]{12,}|ghp_[A-Za-z0-9]{12,}|AKIA[0-9A-Z]{16}|Bearer\s+[A-Za-z0-9._-]{12,}|token=[A-Za-z0-9._-]{8,}|password=[^&\s]{4,})\b"#),
      (.phone, #"(?<!\d)1[3-9]\d{9}(?!\d)"#),
      (.identity, #"(?<!\d)(?:\d{17}[\dXx]|\d{16,19})(?!\d)"#),
      (.credentialURL, #"https?://[^\s/:@]+:[^\s/:@]+@[^\s]+"#),
    ]
    return defs.compactMap { category, raw in
      guard let regex = try? NSRegularExpression(pattern: raw) else { return nil }
      return Pattern(category: category, regex: regex)
    }
  }()

  @concurrent static func find(in image: CGImage, marks: [Mark] = []) async throws -> [RedactionSuggestion] {
    try await ReadingWorker.run {
      try ClipImageReader.Inspection.redactions.perform(image, marks: marks.isEmpty ? nil : marks).suggestions
    }
  }

  static func detect(in image: CGImage) throws -> [RedactionSuggestion] {
    try Task.checkCancellation()
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    // These patterns target ASCII identifiers. With Chinese first, Vision
    // can substitute C for @ in an otherwise exact address. Keep both
    // languages for mixed labels and never guess missing punctuation.
    request.recognitionLanguages = ["en-US", "zh-Hans"]
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: image).perform([request])
    try Task.checkCancellation()

    var suggestions: [RedactionSuggestion] = []
    for observation in request.results ?? [] {
      try Task.checkCancellation()
      guard let candidate = observation.topCandidates(1).first else { continue }
      let text = candidate.string
      let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)

      for pattern in patterns {
        for match in pattern.regex.matches(in: text, range: nsRange) {
          guard let swiftRange = Range(match.range, in: text) else { continue }
          let visionBox: CGRect
          if let exact = try? candidate.boundingBox(for: swiftRange)?.boundingBox {
            visionBox = exact
          } else {
            visionBox = observation.boundingBox
          }
          // Scale padding with line height so ascenders, descenders and AA halos stay fully covered on Retina.
          let boxPxH = visionBox.height * Double(image.height)
          let padPxX = min(20.0, max(6.0, boxPxH * 0.22))
          let padPxY = min(14.0, max(5.0, boxPxH * 0.16))
          let padX = padPxX / Double(max(1, image.width))
          let padY = padPxY / Double(max(1, image.height))
          // Convert Vision normalized coordinates (bottom-left origin) to Mark coordinates (top-left origin).
          let topLeft = CGRect(
            x: max(0, visionBox.minX - padX),
            y: max(0, 1.0 - visionBox.maxY - padY),
            width: min(1, visionBox.width + padX * 2),
            height: min(1, visionBox.height + padY * 2)
          ).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
          guard !topLeft.isEmpty else { continue }
          // Deduplicate heavily overlapping suggestions
          if !suggestions.contains(where: { existing in
            let inter = existing.unitRect.intersection(topLeft)
            let area = min(existing.unitRect.width * existing.unitRect.height, topLeft.width * topLeft.height)
            return area > 0 && (inter.width * inter.height) / area > 0.7
          }) {
            suggestions.append(RedactionSuggestion(category: pattern.category, unitRect: topLeft))
          }
        }
      }
    }
    return suggestions.sorted { a, b in
      if abs(a.unitRect.minY - b.unitRect.minY) > 0.02 { return a.unitRect.minY < b.unitRect.minY }
      return a.unitRect.minX < b.unitRect.minX
    }
  }

  struct CleanExportAudit: Equatable, Sendable {
    let frameCount: Int
    let hasSensitiveMetadata: Bool
    let leakedTokens: [String]
    var passed: Bool { frameCount == 1 && !hasSensitiveMetadata && leakedTokens.isEmpty }
  }

  /// Check our raster exports for extra frames, source metadata, thumbnails and visible tokens.
  /// An unavailable recognizer must not turn into a successful audit.
  static func auditCleanExport(
    _ data: Data, forbiddenSubstrings: [String],
    recognize: (CGImage) throws -> String = { try ImageReading.words($0, layout: .original) }
  ) throws -> CleanExportAudit {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      CGImageSourceGetStatus(source) == .statusComplete,
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    else {
      return CleanExportAudit(frameCount: 0, hasSensitiveMetadata: true, leakedTokens: forbiddenSubstrings)
    }
    let frames = CGImageSourceGetCount(source)
    var hasSensitiveMeta = !ExportRasterAudit.hasOnlyPrimaryImage(data, source: source)
    if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
      if let gps = props[kCGImagePropertyGPSDictionary] as? [String: Any], !gps.isEmpty {
        hasSensitiveMeta = true
      }
      if let iptc = props[kCGImagePropertyIPTCDictionary] as? [String: Any], !iptc.isEmpty {
        hasSensitiveMeta = true
      }
      if let exif = props[kCGImagePropertyExifDictionary] as? [String: Any] {
        let benignExif: Set<String> = [
          kCGImagePropertyExifPixelXDimension as String,
          kCGImagePropertyExifPixelYDimension as String,
          kCGImagePropertyExifColorSpace as String,
        ]
        if exif.keys.contains(where: { !benignExif.contains($0) }) {
          hasSensitiveMeta = true
        }
      }
    }
    if let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
      let tags = CGImageMetadataCopyTags(metadata) as? [CGImageMetadataTag]
    {
      let benignPrefixes: Set<String> = ["tiff", "exif", "png", "jfif"]
      let benignNames: Set<String> = [
        "Orientation", "PixelXDimension", "PixelYDimension", "ColorSpace",
        "XResolution", "YResolution", "ResolutionUnit", "TileWidth", "TileLength",
      ]
      for tag in tags {
        let prefix = (CGImageMetadataTagCopyPrefix(tag) as String?)?.lowercased() ?? ""
        let name = (CGImageMetadataTagCopyName(tag) as String?) ?? ""
        if !(benignPrefixes.contains(prefix) && benignNames.contains(name)) {
          hasSensitiveMeta = true
        }
      }
    }

    let recognized = try recognize(image)
    let leaked = forbiddenSubstrings.filter { !$0.isEmpty && recognized.localizedCaseInsensitiveContains($0) }
    return CleanExportAudit(frameCount: frames, hasSensitiveMetadata: hasSensitiveMeta, leakedTokens: leaked)
  }

  static func verifyCleanExport(_ data: Data, forbiddenSubstrings: [String]) throws -> Bool {
    try auditCleanExport(data, forbiddenSubstrings: forbiddenSubstrings).passed
  }
}
