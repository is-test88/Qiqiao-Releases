import AppKit
import Testing

@testable import Qiqiao

@MainActor @Test func powerStatusIndicatorPreservesBirdAndCollapseMark() throws {
  _ = NSApplication.shared
  let button = NSButton(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
  let badge = WakeIndicator()
  for collapsed in [false, true] {
    let image = PowerStatusIcon.bird(label: "七巧", collapsed: collapsed)
    button.image = image
    let original = image.tiffRepresentation
    for colored in [true, false] {
      badge.update(on: button, active: true, colored: colored)
      button.layoutSubtreeIfNeeded()
      #expect(button.image === image && image.isTemplate)
      #expect(image.tiffRepresentation == original)
      #expect(badge.superview === button && badge.hitTest(.zero) == nil)
      #expect(button.bounds.contains(badge.frame) && badge.frame.width == 6)
      let color = try #require(badge.layer?.backgroundColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) })
      #expect(color.redComponent > 0.95)
      #expect(colored ? color.blueComponent < 0.2 : color.blueComponent > 0.95)
      badge.update(on: button, active: false, colored: colored)
      #expect(badge.superview == nil)
    }
  }
}

@MainActor @Test func idleBirdKeepsThreeFoldsAndTransparentSeamsAtBothScales() throws {
  for collapsed in [false, true] {
    let image = PowerStatusIcon.bird(label: "七巧", collapsed: collapsed)
    #expect(image.size == NSSize(width: 20, height: 18))
    for scale in [1, 2] {
      let width = 20 * scale
      let height = 18 * scale
      let context = try #require(
        CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.byteOrder32Big.rawValue))
      context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
      image.draw(in: CGRect(origin: .zero, size: image.size))
      NSGraphicsContext.restoreGraphicsState()
      defer { withExtendedLifetime(context) {} }
      let rgba = try #require(context.data).assumingMemoryBound(to: UInt8.self)
      // The alpha mask sets contrast for both white-on-dark and black-on-light.
      func alpha(_ x: Int, _ y: Int) -> UInt8 {
        rgba[(y * width + x) * 4 + 3]
      }
      #expect((alpha(3 * scale, 3 * scale) > 200) == collapsed)
      for (x, y) in [(13, 4), (5, 12), (14, 11)] {
        #expect(alpha(x * scale, y * scale) > 245)
      }
      for x in 7 * scale..<17 * scale {
        #expect(alpha(x, 7 * scale) < 20)
      }
      for i in 0..<4 {
        #expect(alpha((7 + i) * scale, (9 + i) * scale) < 45)
      }
      let solid = (0..<(width * height)).filter { rgba[$0 * 4 + 3] > 245 }.count
      #expect(solid > 65 * scale * scale && solid < 115 * scale * scale)
    }
  }
}
