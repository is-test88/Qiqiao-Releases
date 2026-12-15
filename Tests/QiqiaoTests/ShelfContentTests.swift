import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Qiqiao

private func restoredContent(_ item: ShelfContent) throws -> ShelfContent {
  try JSONDecoder().decode(ShelfContent.self, from: JSONEncoder().encode(item))
}

private func shelfContentImage(_ type: UTType, frames: Int = 1, orientation: Int = 1) throws -> Data
{
  let context = try #require(
    CGContext(
      data: nil, width: 16, height: 8, bitsPerComponent: 8,
      bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.clear(CGRect(x: 0, y: 0, width: 16, height: 8))
  context.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
  let image = try #require(context.makeImage())
  let data = NSMutableData()
  let destination = try #require(
    CGImageDestinationCreateWithData(data, type.identifier as CFString, frames, nil))
  let metadata: [CFString: Any] = [
    kCGImagePropertyOrientation: orientation,
    kCGImagePropertyGPSDictionary: [
      kCGImagePropertyGPSLatitude: 20.25, kCGImagePropertyGPSLatitudeRef: "N",
      kCGImagePropertyGPSLongitude: 120.25, kCGImagePropertyGPSLongitudeRef: "E",
    ] as [CFString: Any],
    kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: "synthetic-private-marker"],
  ]
  for _ in 0..<frames { CGImageDestinationAddImage(destination, image, metadata as CFDictionary) }
  try #require(CGImageDestinationFinalize(destination))
  return data as Data
}

private func shelfContentInfo(_ data: Data) throws -> [CFString: Any] {
  let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
  return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
}

@Test func shelfContentExportsExactTextAndPrivateNames() throws {
  let text = "  项目\tA\r\n 讨论\u{202e}记录\0"
  let value = try restoredContent(.text(text))
  try value.validate()
  #expect(value.title == "项目 A 讨论 记录")
  #expect(try value.encodedFile() == Data(text.utf8))
  let link = try #require(URL(string: "https://example.com/private?secret=yes"))
  for (item, prefix, suffix) in [
    (value, "文字-", ".txt"), (.link(link), "链接-", ".webloc"), (.png(Data()), "图片-", ".png"),
  ] {
    let name = item.filename
    #expect(name != item.filename && name.hasPrefix(prefix) && name.hasSuffix(suffix))
    let raw = name.dropFirst(prefix.count).dropLast(suffix.count)
    #expect(UUID(uuidString: String(raw)) != nil)
    #expect(!item.symbol.isEmpty)
  }
  let bytes = String(repeating: "é", count: 512 * 1024)
  try ShelfContent.text(bytes).validate()
  #expect(throws: (any Error).self) { try ShelfContent.text(bytes + "A").validate() }
  #expect(throws: (any Error).self) { try ShelfContent.text("").encodedFile() }
}

@Test func shelfContentWeblocContainsOnlyTheValidatedURL() throws {
  for raw in ["https://example.com:8443/a?x=1&b=2#y", "http://example.com/page"] {
    let url = try #require(URL(string: raw))
    let value = try restoredContent(.link(url))
    try value.validate()
    #expect(value.title == "example.com")
    let data = try value.encodedFile()
    let file =
      try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String]
    #expect(file == ["URL": url.absoluteString])
  }
  for raw in [
    "file:///etc/hosts", "javascript:alert(1)", "data:text/plain,hello", "https:/nohost",
    "http://name@example.com", "https://name:password@example.com", "https://@example.com",
    "https://name%40example.com", "https://%0Aexample.com", "http://example.com:70000",
  ] {
    let url = try #require(URL(string: raw))
    let restored = try restoredContent(.link(url))
    #expect(throws: (any Error).self) { try restored.validate() }
    #expect(throws: (any Error).self) { try restored.encodedFile() }
  }
}

@Test func shelfContentReencodesOrientedTIFFAndJPEGWithoutLocation() throws {
  for type in [UTType.tiff, .jpeg] {
    let data = try shelfContentImage(type, orientation: 6)
    let metadata = try shelfContentInfo(data)
    try #require(metadata[kCGImagePropertyGPSDictionary] != nil)
    let value = try ShelfContent.image(data)
    guard case .png(let bytes) = value else {
      Issue.record("图片未转换成 PNG")
      return
    }
    let restored = try restoredContent(value)
    try restored.validate()
    for output in [bytes, try restored.encodedFile()] {
      let info = try shelfContentInfo(output)
      #expect(info[kCGImagePropertyGPSDictionary] == nil)
      #expect(info[kCGImagePropertyPixelWidth] as? Int == 8)
      #expect(info[kCGImagePropertyPixelHeight] as? Int == 16)
      if type == .tiff { #expect(info[kCGImagePropertyHasAlpha] as? Bool == true) }
    }
  }
}

@Test func shelfContentRestoredPNGIsSanitizedAndMislabeledDataRejected() throws {
  let png = try shelfContentImage(.png)
  let marker = Data("synthetic-private-marker".utf8)
  try #require(png.range(of: marker) != nil)
  let restored = try restoredContent(.png(png))
  try restored.validate()
  let output = try restored.encodedFile()
  #expect(output.range(of: marker) == nil)
  #expect(try shelfContentInfo(output)[kCGImagePropertyHasAlpha] as? Bool == true)
  for data in [
    Data(), Data([1, 2, 3]), try shelfContentImage(.tiff), Data(count: ShelfContent.pngLimit + 1),
  ] {
    let invalid = ShelfContent.png(data)
    #expect(throws: (any Error).self) { try invalid.validate() }
    #expect(throws: (any Error).self) { try invalid.encodedFile() }
  }
  let multiple = try shelfContentImage(.tiff, frames: 2)
  #expect(throws: (any Error).self) { try ShelfContent.image(multiple) }
}

@Test func shelfContentRejectsCompressedImagesBeyondPixelBudget() throws {
  let width = 4001
  let height = 4000
  let context = try #require(
    CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
      bitmapInfo: CGImageAlphaInfo.none.rawValue))
  let image = try #require(context.makeImage())
  let data = NSMutableData()
  let destination = try #require(
    CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
  CGImageDestinationAddImage(destination, image, nil)
  try #require(CGImageDestinationFinalize(destination))
  try #require(data.length < ShelfContent.pngLimit)
  #expect(throws: (any Error).self) { try ShelfContent.image(data as Data) }
  #expect(throws: (any Error).self) { try ShelfContent.png(data as Data).validate() }
}
