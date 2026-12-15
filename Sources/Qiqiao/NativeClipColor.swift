import AppKit
import Foundation

// Only unpremultiplied sRGB bytes cross the main actor or enter history.
struct NativeClipColor: Sendable, Equatable {
  let rgba: Data
  private static let limit = 64 * 1024

  init?(rgba: Data) {
    guard rgba.count == 4 else { return nil }
    self.rgba = Data(rgba)
  }

  private static let digits = Array("0123456789ABCDEF".utf8)
  var hex: String {
    let count = rgba.last == 255 ? 3 : 4
    var result = [UInt8](repeating: 35, count: 1 + count * 2)
    for (index, byte) in rgba.prefix(count).enumerated() {
      result[1 + 2 * index] = Self.digits[Int(byte >> 4)]
      result[2 + 2 * index] = Self.digits[Int(byte & 15)]
    }
    return String(decoding: result, as: UTF8.self)
  }

  @MainActor static func read(_ bytes: Data) -> Self? {
    guard bytes.count <= limit, bytes.starts(with: "bplist00".utf8),
      plausibleArchive(bytes),
      let color = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: bytes),
      color.type != .pattern, let rgb = color.usingColorSpace(.sRGB),
      rgb.type == .componentBased, rgb.colorSpace.colorSpaceModel == .rgb
    else { return nil }
    let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent]
    guard components.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { return nil }
    return Self(rgba: Data(components.map { UInt8(($0 * 255).rounded()) }))
  }

  @MainActor func encoded() -> Data? {
    let values = rgba.map { CGFloat($0) / 255 }
    let color = NSColor(
      srgbRed: values[0], green: values[1], blue: values[2], alpha: values[3])
    guard let data = try? NSKeyedArchiver.archivedData(
      withRootObject: color, requiringSecureCoding: true), data.count <= Self.limit
    else { return nil }
    return data
  }

  // Reject nested image graphs before AppKit constructs them. Some malformed component
  // strings would otherwise be silently interpreted as black by the color decoder.
  private static func plausibleArchive(_ bytes: Data) -> Bool {
    guard let archive = try? PropertyListSerialization.propertyList(from: bytes, format: nil)
      as? [String: Any], archive["$archiver"] as? String == "NSKeyedArchiver",
      let objects = archive["$objects"] as? [Any], objects.count <= 32
    else { return false }
    var hasColor = false
    var hasSpace = false
    for case let record as [String: Any] in objects {
      if let type = record["$classname"] as? String {
        guard ["NSColor", "NSColorSpace", "NSData", "NSString"].contains(type) else { return false }
        if type == "NSColor" { hasColor = true }
      }
      guard record["NSImage"] == nil else { return false }
      guard let raw = record["NSColorSpace"] else { continue }
      guard let space = raw as? NSNumber, CFGetTypeID(space) == CFNumberGetTypeID(),
        !CFNumberIsFloatType(space), let code = space as? Int else { return false }
      hasSpace = true
      let field: String
      let count: Int
      switch code {
      case 1, 2: (field, count) = ("NSRGB", 3)
      case 3, 4: (field, count) = ("NSWhite", 1)
      case 5: (field, count) = ("NSCMYK", 4)
      case 6:
        guard record["NSCatalogName"] != nil, record["NSColorName"] != nil else { return false }
        continue
      default: return false
      }
      guard numbers(record[field], count: count...count + 1) else { return false }
      if let components = record["NSComponents"] {
        guard numbers(components, count: (count + 1)...(count + 1)) else { return false }
      }
    }
    return hasColor && hasSpace
  }

  private static func numbers(_ raw: Any?, count: ClosedRange<Int>) -> Bool {
    guard var data = raw as? Data, data.count <= 256 else { return false }
    if data.last == 0 { data.removeLast() }
    guard let text = String(data: data, encoding: .ascii) else { return false }
    let parts = text.split(separator: " ")
    return count.contains(parts.count) && parts.allSatisfy {
      guard let value = Double($0) else { return false }
      return value.isFinite && (0...1).contains(value)
    }
  }
}
