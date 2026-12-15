import AppKit
import Testing

@testable import Qiqiao

private func swatch(_ gray: CGFloat) throws -> CGImage {
  let c = try #require(
    CGContext(
      data: nil, width: 280, height: 140, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  )
  c.setFillColor(gray: 1, alpha: 1)
  c.fill(CGRect(x: 0, y: 0, width: 280, height: 140))
  c.setFillColor(gray: gray, alpha: 1)
  c.fill(CGRect(x: 75, y: 0, width: 60, height: 140))
  return try #require(c.makeImage())
}

@Test func redactionPrecedesMosaicSampling() throws {
  let mask = Mark(ink: .redact, points: [CGPoint(x: 0.26, y: 0), CGPoint(x: 0.49, y: 1)])
  let blur = Mark(ink: .mosaic, points: [.zero, CGPoint(x: 1, y: 1)])
  let first = try #require(Flatten.image(swatch(0), marks: [mask, blur]))
  let second = try #require(Flatten.image(swatch(1), marks: [blur, mask]))
  let a = try #require(first.dataProvider?.data)
  let b = try #require(second.dataProvider?.data)
  #expect(CFEqual(a, b))
}
