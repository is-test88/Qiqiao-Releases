import SwiftUI

struct EditorColor: Equatable {
  enum Format: String, CaseIterable {
    case hex = "HEX"
    case rgb = "RGB"
  }
  let red, green, blue, alpha: Int

  func text(_ format: Format) -> String {
    switch format {
    case .hex:
      return String(format: "#%02X%02X%02X", red, green, blue)
        + (alpha == 255 ? "" : String(format: "%02X", alpha))
    case .rgb:
      let channels = "\(red), \(green), \(blue)"
      if alpha == 255 { return "rgb(\(channels))" }
      let opacity = String(
        format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), Double(alpha) / 255)
      return "rgba(\(channels), \(opacity))"
    }
  }

  static func sample(
    _ image: CGImage, at point: CGPoint, in viewport: CGSize, marks: [Mark],
    mosaic: CGImage? = nil, previewMasks: [Mark] = []
  ) -> Self? {
    guard viewport.width > 0, viewport.height > 0, viewport.width.isFinite,
      viewport.height.isFinite,
      point.x.isFinite, point.y.isFinite, point.x >= 0, point.y >= 0,
      point.x <= viewport.width, point.y <= viewport.height,
      let space = CGColorSpace(name: CGColorSpace.sRGB),
      let c = CGContext(
        data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          | CGBitmapInfo.byteOrder32Big.rawValue)
    else { return nil }
    let masks = marks.filter { $0.ink == .redact }
    if marks.contains(where: { $0.ink == .mosaic }), mosaic == nil || masks != previewMasks {
      return nil
    }

    // Clip the export drawing to one native pixel. Keep the original size for line
    // widths, text and mosaic cells, regardless of the window's display scale.
    let size = CGSize(width: image.width, height: image.height)
    let x = min(size.width - 1, floor(point.x / viewport.width * size.width))
    let y = min(size.height - 1, floor(point.y / viewport.height * size.height))
    c.translateBy(x: -x, y: 1 + y - size.height)
    c.draw(image, in: CGRect(origin: .zero, size: size))
    c.translateBy(x: 0, y: size.height)
    c.scaleBy(x: 1, y: -1)
    for mark in marks where mark.ink != .redact { mark.draw(c, size: size, mosaic: mosaic) }
    for mask in masks { mask.draw(c, size: size) }

    guard let bytes = c.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
    let alpha = Int(bytes[3])
    func channel(_ index: Int) -> Int {
      guard alpha > 0 else { return 0 }
      return min(255, (Int(bytes[index]) * 255 + alpha / 2) / alpha)
    }
    return Self(red: channel(0), green: channel(1), blue: channel(2), alpha: alpha)
  }
}

// Resolve the pointer on demand so resizing or a previous hover can't leave a stale sample.
@MainActor final class EditorPointer {
  weak var surface: NSView?
  var location: (CGPoint, CGSize)? {
    guard let surface, let window = surface.window, window.isKeyWindow,
      !(window.firstResponder is NSTextView)
    else { return nil }
    let point = surface.convert(window.mouseLocationOutsideOfEventStream, from: nil)
    return (CGPoint(x: point.x, y: surface.bounds.height - point.y), surface.bounds.size)
  }
}

// Draw the original directly into the viewport. A resizable SwiftUI Image
// can materialize a second full-size bitmap even for a narrow long-shot preview.
struct EditorBackdrop: NSViewRepresentable {
  let image: CGImage
  func makeNSView(context: Context) -> Surface { Surface() }
  func updateNSView(_ view: Surface, context: Context) {
    guard view.image !== image else { return }
    view.image = image
    view.needsDisplay = true
  }

  final class Surface: NSView {
    var image: CGImage?
    override func draw(_ dirtyRect: NSRect) {
      guard let image, let c = NSGraphicsContext.current?.cgContext else { return }
      c.interpolationQuality = .medium
      c.draw(image, in: bounds)
    }
  }
}

struct EditorPointerSurface: NSViewRepresentable {
  let pointer: EditorPointer
  let original: CGSize
  let marks: [Mark]
  let live: Mark?
  let selected: Int?
  let mosaic: CGImage?
  let previewMasks: [Mark]

  func makeNSView(context: Context) -> Surface { Surface() }
  func updateNSView(_ view: Surface, context: Context) {
    pointer.surface = view
    view.overlay = self
    view.needsDisplay = true
  }

  // Reuse the pointer view for ink. Keep the full-resolution source out of
  // this layer, and use the same top-left coordinates as the exported marks.
  final class Surface: NSView {
    var overlay: EditorPointerSurface?
    override func draw(_ dirtyRect: NSRect) {
      guard let overlay, let c = NSGraphicsContext.current?.cgContext,
        bounds.width > 0, bounds.height > 0 else { return }
      c.saveGState()
      defer { c.restoreGState() }
      c.translateBy(x: 0, y: bounds.height)
      c.scaleBy(x: 1, y: -1)
      overlay.draw(c, size: bounds.size)
    }
  }

  private func draw(_ c: CGContext, size: CGSize) {
    c.scaleBy(x: size.width / original.width, y: size.height / original.height)
    var shown = marks
    if let live {
      if let selected { shown[selected] = live } else { shown.append(live) }
    }
    let currentMosaic = shown.filter { $0.ink == .redact } == previewMasks ? mosaic : nil
    for mark in shown where mark.ink != .redact {
      mark.draw(c, size: original, mosaic: currentMosaic)
    }
    for mark in shown where mark.ink == .redact { mark.draw(c, size: original) }
    if let selected {
      let unit = original.width / size.width
      let r = (live ?? marks[selected]).bounds(original).insetBy(
        dx: -3 * unit, dy: -3 * unit)
      c.setLineWidth(unit * 1.5)
      c.setStrokeColor(CGColor(gray: 1, alpha: 1))
      c.stroke(r)
      c.setStrokeColor(Pigment.blue.color)
      c.setLineDash(phase: 0, lengths: [5 * unit, 3 * unit])
      c.stroke(r)
      shown[selected].drawHandles(c, size: original, unit: unit)
    }
  }
}
