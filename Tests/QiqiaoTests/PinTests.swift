import AppKit
import Testing

@testable import Qiqiao

@Test func pinnedPreviewUsesFlattenedPixels() async throws {
  let c = try #require(
    CGContext(
      data: nil, width: 2400, height: 600, bitsPerComponent: 8, bytesPerRow: 9600,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  )
  c.setFillColor(gray: 1, alpha: 1)
  c.fill(CGRect(x: 0, y: 0, width: 2400, height: 600))
  let source = try #require(c.makeImage())
  let data = try await Flatten.png(
    source, marks: [Mark(ink: .redact, points: [.zero, .init(x: 0.5, y: 0.5)])])
  let pin = try await PinImage.make(data)
  #expect(pin.preview.width == 2048)
  #expect(NSBitmapImageRep(cgImage: pin.preview).colorAt(x: 60, y: 60)?.redComponent == 0)
  let full = try #require(NSBitmapImageRep(data: pin.png))
  #expect(full.pixelsWide == 2400)
  #expect(full.colorAt(x: 60, y: 60)?.greenComponent == 0)
  #expect(pin.fit(CGSize(width: 1200, height: 800)).width == 660)
}
@Test func invalidPinFails() async {
  await #expect(throws: CocoaError.self) { try await PinImage.make(Data()) }
}
