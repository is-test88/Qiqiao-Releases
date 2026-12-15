import AppKit
import Testing

@testable import Qiqiao

private func paper() throws -> CGImage {
  let c = try #require(
    CGContext(
      data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 1600,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  )
  c.setFillColor(gray: 1, alpha: 1)
  c.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
  return try #require(c.makeImage())
}
@Test func highlightKeepsTextAndRedactionStaysOpaque() throws {
  let region = [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.9, y: 0.9)]
  let high = Mark(ink: .highlight, points: region, pigment: .yellow)
  let mask = Mark(
    ink: .redact, points: [.init(x: 0.25, y: 0.25), .init(x: 0.75, y: 0.75)], pigment: .green, opacity: 20)
  let stroke = Mark(
    ink: .line, points: [.init(x: 0, y: 0.15), .init(x: 1, y: 0.15)], pigment: .blue)
  let out = try #require(Flatten.image(try paper(), marks: [high, mask, stroke]))
  let bitmap = NSBitmapImageRep(cgImage: out)
  let tint = try #require(bitmap.colorAt(x: 60, y: 60))
  #expect(tint.blueComponent > 0.5 && tint.blueComponent < 0.8)
  let covered = try #require(bitmap.colorAt(x: 200, y: 100))
  #expect(covered.alphaComponent == 1 && covered.greenComponent > 0.5 && covered.redComponent < 0.1)
  #expect((bitmap.colorAt(x: 200, y: 30)?.redComponent ?? 1) < 0.2)
}
@Test func badgeSequenceAndTextPlacement() async throws {
  let number = Mark(ink: .number, points: [.init(x: 0.2, y: 0.25)], caption: "1")
  let text = Mark(ink: .label, points: [.init(x: 0.5, y: 0.25)], caption: "七巧 ABC")
  #expect(Mark.nextNumber([number, text]) == "2")
  #expect(Mark.nextNumber([text]) == "1")
  let png = try await Flatten.png(try paper(), marks: [number, text])
  let b = try #require(NSBitmapImageRep(data: png))
  #expect((b.colorAt(x: 71, y: 50)?.greenComponent ?? 1) < 0.5)
  let ink = (50..<72).contains { y in
    (200..<270).contains { x in (b.colorAt(x: x, y: y)?.greenComponent ?? 1) < 0.7 }
  }
  #expect(ink)
}
