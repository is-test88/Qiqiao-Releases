import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Qiqiao

@Test func editorExportNamesAndSuffixes() {
  #expect(EditorExport.filename("测试.v2.PNG", format: .jpeg) == "测试.v2.jpg")
  #expect(EditorExport.filename("测试.v2", format: .heic) == "测试.v2.heic")
  #expect(EditorExport.accepts(URL(fileURLWithPath: "/tmp/example.JPEG"), format: .jpeg))
  #expect(EditorExport.accepts(URL(fileURLWithPath: "/tmp/example.jpg"), format: .jpeg))
  #expect(!EditorExport.accepts(URL(fileURLWithPath: "/tmp/example.png"), format: .jpeg))
  #expect(!EditorExport.accepts(URL(fileURLWithPath: "/tmp/example"), format: .heic))
  #expect(!EditorExport.accepts(URL(fileURLWithPath: "/tmp/example.jpg/"), format: .jpeg))
}

@Test func editorExportPreservesMaskAndTransparencyPolicy() async throws {
  let c = try #require(
    CGContext(
      data: nil, width: 256, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  c.clear(CGRect(x: 0, y: 0, width: 256, height: 128))
  c.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
  c.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
  let source = try #require(c.makeImage())
  let mask = Mark(ink: .redact, points: [.zero, CGPoint(x: 0.25, y: 1)])
  let highlight = Mark(ink: .highlight, points: mask.points)
  for format in ShelfImages.Format.allCases {
    let bytes = try await EditorExport.encode(
      source, marks: [mask, highlight], options: ShelfImages(format: format))
    let decoder = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
    #expect(CGImageSourceGetType(decoder) as String? == format.type.identifier)
    let output = try #require(CGImageSourceCreateImageAtIndex(decoder, 0, nil))
    #expect(output.width == 256 && output.height == 128)
    func pixel(_ x: Int) -> EditorColor? {
      EditorColor.sample(
        output, at: CGPoint(x: x, y: 64), in: CGSize(width: 256, height: 128), marks: [])
    }
    let black = try #require(pixel(32))
    #expect(black.alpha == 255)
    #expect(max(black.red, black.green, black.blue) <= 10)
    let red = try #require(pixel(96))
    #expect(red.red >= 230 && red.green <= 25)
    let blank = try #require(pixel(192))
    if format == .png {
      #expect(blank.alpha == 0)
    } else {
      #expect(blank.alpha == 255)
      #expect(min(blank.red, blank.green, blank.blue) >= 245)
    }
  }
}

@Test func editorExportQualityChangesJPEGEncoding() async throws {
  let c = try #require(
    CGContext(
      data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  for x in 0..<128 {
    c.setFillColor(gray: CGFloat((x * 73) % 127) / 127, alpha: 1)
    c.fill(CGRect(x: x, y: 0, width: 1, height: 128))
  }
  let image = try #require(c.makeImage())
  let compact = try await EditorExport.encode(
    image, marks: [], options: ShelfImages(format: .jpeg, quality: 60))
  let fine = try await EditorExport.encode(
    image, marks: [], options: ShelfImages(format: .jpeg, quality: 95))
  #expect(compact.count < fine.count)
}
