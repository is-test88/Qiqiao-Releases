import AppKit
import Testing

@testable import Qiqiao

@Test func frostedMosaicNeverCoversRedaction() async throws {
  let c = try #require(
    CGContext(
      data: nil, width: 140, height: 140, bitsPerComponent: 8, bytesPerRow: 560,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  )
  c.setFillColor(gray: 1, alpha: 1)
  c.fill(CGRect(x: 0, y: 0, width: 140, height: 140))
  c.setFillColor(gray: 0, alpha: 1)
  c.fill(CGRect(x: 0, y: 70, width: 7, height: 70))
  let image = try #require(c.makeImage())
  let mask = Mark(ink: .redact, points: [.init(x: 0.4, y: 0.4), .init(x: 0.6, y: 0.6)])
  let mosaic = Mark(ink: .mosaic, points: [.zero, .init(x: 1, y: 1)])
  let data = try await Flatten.png(image, marks: [mask, mosaic])
  let result = try await ImageTools.decode(data: data)
  let b = NSBitmapImageRep(cgImage: result)
  #expect(b.colorAt(x: 70, y: 70)?.redComponent == 0)
  #expect(try #require(b.colorAt(x: 3, y: 3)?.greenComponent) < #require(b.colorAt(x: 26, y: 3)?.greenComponent))
  #expect(b.colorAt(x: 3, y: 3)?.greenComponent != b.colorAt(x: 3, y: 125)?.greenComponent)
  #expect(b.colorAt(x: 3, y: 125)?.greenComponent == 1)
}
@Test func corruptImageIsRejected() async {
  await #expect(throws: CocoaError.self) { try await ImageTools.decode(data: Data([0, 12, 44])) }
}
