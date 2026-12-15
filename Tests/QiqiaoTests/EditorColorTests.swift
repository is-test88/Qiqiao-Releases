import AppKit
import Testing

@testable import Qiqiao

private func colorSwatch(_ space: CFString = CGColorSpace.sRGB) throws -> CGImage {
  let context = try #require(
    CGContext(
      data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: space)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.setFillColor(red: 0.8, green: 0.4, blue: 0.2, alpha: 1)
  context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
  context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
  context.fill(CGRect(x: 31, y: 0, width: 1, height: 1))
  return try #require(context.makeImage())
}

@Test func editorColorBoundsAndFormat() throws {
  let image = try colorSwatch()
  let size = CGSize(width: 16, height: 12)
  func sample(_ x: CGFloat, _ y: CGFloat) -> EditorColor? {
    EditorColor.sample(image, at: CGPoint(x: x, y: y), in: size, marks: [])
  }
  #expect(sample(0, 0)?.text(.hex) == "#CC6633")
  #expect(sample(16, 12)?.text(.rgb) == "rgb(0, 0, 255)")
  #expect(sample(15.5, 11.5)?.text(.hex) == "#0000FF")
  #expect(sample(15.49, 11.5)?.text(.hex) == "#CC6633")
  #expect(sample(-1, 0) == nil)
  #expect(sample(0, .nan) == nil)
  #expect(sample(16.1, 12) == nil)
  let translucent = EditorColor(red: 17, green: 0, blue: 255, alpha: 128)
  #expect(translucent.text(.hex) == "#1100FF80")
  #expect(translucent.text(.rgb) == "rgba(17, 0, 255, 0.502)")
}

@Test func editorColorMatchesMaskedExport() async throws {
  let image = try colorSwatch(CGColorSpace.displayP3)
  let size = CGSize(width: image.width, height: image.height)
  let mask = Mark(ink: .redact, points: [.zero, CGPoint(x: 0.25, y: 0.5)])
  let blur = Mark(ink: .mosaic, points: [.zero, CGPoint(x: 0.5, y: 1)])
  let highlight = Mark(ink: .highlight, points: [.zero, CGPoint(x: 0.75, y: 1)])
  let marks = [mask, blur, highlight]
  let maskedPreview = await Flatten.preview(image, masks: [mask])
  let preview = try #require(maskedPreview)
  let export = try #require(Flatten.image(image, marks: marks))
  #expect(EditorColor.sample(image, at: .zero, in: size, marks: marks, mosaic: preview) == nil)
  for y in 0..<image.height {
    for x in 0..<image.width {
      let point = CGPoint(x: x, y: y)
      let pixel = try #require(
        EditorColor.sample(
          image, at: point, in: size, marks: marks,
          mosaic: preview, previewMasks: [mask]))
      if x == 0 && y == 0 { #expect(pixel.text(.hex) == "#000000") }
      let expected = try #require(EditorColor.sample(export, at: point, in: size, marks: []))
      #expect(abs(pixel.red - expected.red) <= 1)
      #expect(abs(pixel.green - expected.green) <= 1)
      #expect(abs(pixel.blue - expected.blue) <= 1)
    }
  }
}

@MainActor @Test func editorOverlayKeepsTopLeftMaskWhenScaled() throws {
  let view = EditorPointerSurface.Surface(frame: CGRect(x: 0, y: 0, width: 32, height: 24))
  let mask = Mark(ink: .redact, points: [.zero, CGPoint(x: 0.35, y: 0.35)])
  view.overlay = EditorPointerSurface(pointer: EditorPointer(),
    original: CGSize(width: 64, height: 48), marks: [mask], live: nil, selected: nil,
    mosaic: nil, previewMasks: [])
  let context = try #require(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8,
    bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  NSGraphicsContext.saveGraphicsState()
  defer { NSGraphicsContext.restoreGraphicsState() }
  NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
  view.draw(view.bounds)
  let result = try #require(context.makeImage())
  func alpha(_ y: CGFloat) -> Int? {
    EditorColor.sample(result, at: CGPoint(x: 4, y: y), in: view.bounds.size, marks: [])?.alpha
  }
  #expect(alpha(4) == 255)
  #expect(alpha(20) == 0)
}

@MainActor @Test func scrollPreviewDropsOldPixelsOnReplacementAndClose() throws {
  let view = ScrollPreview(frame: CGRect(x: 0, y: 0, width: 32, height: 24))
  let first = try colorSwatch()
  let second = try colorSwatch()
  view.show(first)
  #expect((view.layer?.contents as AnyObject?) === first)
  view.show(second)
  #expect((view.layer?.contents as AnyObject?) === second)
  view.show(nil)
  #expect(view.layer?.contents == nil)
}

@MainActor @Test func editorBackdropKeepsSourceOrientation() throws {
  let view = EditorBackdrop.Surface(frame: CGRect(x: 0, y: 0, width: 32, height: 24))
  let source = try colorSwatch()
  view.image = source
  let context = try #require(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8,
    bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  NSGraphicsContext.saveGraphicsState()
  defer { NSGraphicsContext.restoreGraphicsState() }
  NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
  view.draw(view.bounds)
  let result = try #require(context.makeImage())
  for point in [CGPoint.zero, CGPoint(x: 31, y: 23)] {
    let pixel = EditorColor.sample(result, at: point, in: view.bounds.size, marks: [])
    #expect(pixel == EditorColor.sample(source, at: point, in: view.bounds.size, marks: []))
  }
}
