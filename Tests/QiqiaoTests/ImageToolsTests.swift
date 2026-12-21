import AppKit
import Testing

@testable import Qiqiao

@Test func safeMosaicIsIrreversibleAndNeverCoversRedaction() async throws {
  func sample(secretGray: CGFloat) throws -> CGImage {
    let c = try #require(
      CGContext(
        data: nil, width: 140, height: 140, bitsPerComponent: 8, bytesPerRow: 560,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    )
    c.setFillColor(gray: 1, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: 140, height: 140))
    c.setFillColor(gray: secretGray, alpha: 1)
    c.fill(CGRect(x: 0, y: 70, width: 7, height: 70))
    return try #require(c.makeImage())
  }
  let mask = Mark(ink: .redact, points: [.init(x: 0.4, y: 0.4), .init(x: 0.6, y: 0.6)])
  let mosaic = Mark(ink: .mosaic, points: [.zero, .init(x: 1, y: 1)])
  let darkData = try await Flatten.png(try sample(secretGray: 0), marks: [mask, mosaic])
  let lightData = try await Flatten.png(try sample(secretGray: 1), marks: [mask, mosaic])
  #expect(darkData == lightData)
  let result = try await ImageTools.decode(data: darkData)
  let b = NSBitmapImageRep(cgImage: result)
  #expect(b.colorAt(x: 70, y: 70)?.redComponent == 0)
  var colors = Set<Int>()
  for y in stride(from: 4, to: 136, by: 12) {
    for x in stride(from: 4, to: 136, by: 12) {
      guard !(54...86).contains(x) || !(54...86).contains(y),
        let color = b.colorAt(x: x, y: y) else { continue }
      #expect(color.alphaComponent == 1)
      colors.insert(Int((color.redComponent * 255).rounded()))
    }
  }
  #expect(colors.count >= 4)
}
@Test func corruptImageIsRejected() async {
  await #expect(throws: CocoaError.self) { try await ImageTools.decode(data: Data([0, 12, 44])) }
}
