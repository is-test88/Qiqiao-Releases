import AppKit
import Testing

@testable import Qiqiao

// A non-ordered panel tests AppKit hit targets without taking focus.
// The separate RegionCaptureProbe also reads back two WindowServer windows.
@Test @MainActor func regionLayeredSelectionKeepsItsPixelsAndHitTargetsAfterUndo() async throws {
  _ = NSApplication.shared
  let bounds = CGRect(x: 0, y: 0, width: 800, height: 500)
  let display = ShotDisplay(id: 44, frame: bounds, quartz: bounds, scale: 1)
  let context = try #require(CGContext(data: nil, width: 800, height: 500, bitsPerComponent: 8,
    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
  context.fill(bounds)
  let image = try #require(context.makeImage())
  let view = RegionView(frame: bounds)
  view.stillDisplay = display
  view.action = { _, _ in }
  var reads = 0
  view.freeze = { _ in
    reads += 1
    return SelectionStill(image: image, canvas: bounds, scale: 1, window: false)
  }
  view.configureCapture(on: display, previous: nil, options: ShotOptions(snap: false), reselect: false) {}
  let panel = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                      backing: .buffered, defer: false)
  panel.isReleasedWhenClosed = false
  panel.contentView = view
  defer {
    view.discardStill(keepOpening: false)
    panel.contentView = nil
    panel.close()
  }
  func drag(_ a: CGPoint, _ b: CGPoint) throws {
    func event(_ type: NSEvent.EventType, _ p: CGPoint) throws -> NSEvent {
      try #require(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    view.mouseDown(with: try event(.leftMouseDown, a))
    view.mouseDragged(with: try event(.leftMouseDragged, b))
    view.mouseUp(with: try event(.leftMouseUp, b))
    panel.display()
  }
  func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = []) throws {
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
      timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: text,
      charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    view.keyDown(with: event)
    panel.display()
  }
  func checkSelection() throws {
    try #require(view.wantsUpdateLayer)
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: bounds))
    view.cacheDisplay(in: bounds, to: bitmap)
    let inside = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
    let outside = try #require(bitmap.colorAt(x: 8, y: bitmap.pixelsHigh / 2))
    #expect(inside.redComponent > 0.9 && inside.blueComponent < 0.2)
    #expect(outside.redComponent < inside.redComponent - 0.1 && outside.redComponent > 0.45)
    #expect(view.hitTest(CGPoint(x: 720, y: 400)) === view)
  }
  view.freezeOpeningFrame()
  _ = try await view.stillTask?.value
  try drag(CGPoint(x: 80, y: 100), CGPoint(x: 720, y: 400))
  try checkSelection()
  try key(18, "1")
  try drag(CGPoint(x: 175, y: 140), CGPoint(x: 240, y: 225))
  #expect(view.marks.count == 1 && view.wantsUpdateLayer)
  try key(6, "z", .command)
  #expect(view.marks.isEmpty && reads == 1)
  try checkSelection()
}

private let previewBounds = CGRect(x: 0, y: 0, width: 192, height: 112)

@MainActor private func previewBitmap() throws -> CGContext {
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  return try #require(CGContext(data: nil, width: 192, height: 112, bitsPerComponent: 8,
    bytesPerRow: 192 * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
}

@MainActor private func renderPreview(_ root: CALayer) throws -> [UInt8] {
  let output = try previewBitmap()
  root.render(in: output)
  let bytes = try #require(output.data).assumingMemoryBound(to: UInt8.self)
  return withExtendedLifetime(output) { Array(UnsafeBufferPointer(start: bytes, count: 192 * 112 * 4)) }
}

@Test @MainActor func regionPreviewMasksEveryCoveredPixelWithoutUsingHiddenColors() throws {
  let mosaic = Mark(ink: .mosaic, points: [CGPoint(x: 0.19, y: 0.23), CGPoint(x: 0.71, y: 0.59)])
  let solid = Mark(ink: .redact, points: [CGPoint(x: 0.68, y: 0.16), CGPoint(x: 0.9, y: 0.69)])
  let number = Mark(ink: .number, points: [CGPoint(x: 0.4, y: 0.42)], caption: "3")
  let boxes = [mosaic, solid].map { $0.coverage(in: previewBounds.size) }
  func pixels(with privateColor: CGColor) throws -> [UInt8] {
    let input = try previewBitmap()
    input.setFillColor(CGColor(gray: 0.9, alpha: 1))
    input.fill(previewBounds)
    input.translateBy(x: 0, y: previewBounds.height)
    input.scaleBy(x: 1, y: -1)
    input.setFillColor(privateColor)
    for box in boxes { input.fill(box) }
    let photo = try #require(input.makeImage())
    let marks = RegionMarkPreview(marks: [mosaic, solid, number], source: photo, focus: nil, draft: nil)
    let canvas = CALayer()
    canvas.anchorPoint = .zero
    canvas.masksToBounds = true
    let root = CALayer()
    root.frame = previewBounds
    root.addSublayer(canvas)
    marks.present(in: canvas, rect: previewBounds, scale: 1)
    return try renderPreview(root)
  }
  let first = try pixels(with: CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
  let second = try pixels(with: CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
  #expect(first == second)
  var translucent = 0, leaking = 0
  for y in 0..<112 {
    for x in 0..<192 {
      let point = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
      let offset = (y * 192 + x) * 4
      if boxes.contains(where: { $0.contains(point) }) {
        if first[offset + 3] != 255 { translucent += 1 }
        if abs(Int(first[offset]) - Int(first[offset + 2])) > 4 { leaking += 1 }
      }
    }
  }
  #expect(translucent == 0)
  #expect(leaking == 0)
}

@Test @MainActor func regionOverlayClipsSnappedPixelsAndRestoresOpeningAfterLeavingWindow() throws {
  func image(_ color: CGColor) throws -> CGImage {
    let ctx = try previewBitmap()
    ctx.setFillColor(color)
    ctx.fill(previewBounds)
    return try #require(ctx.makeImage())
  }
  let source = try image(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
  let snapped = try image(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
  let display = ShotDisplay(id: 44, frame: previewBounds, quartz: previewBounds, scale: 1)
  let still = SelectionStill(image: snapped, canvas: previewBounds, scale: 1, window: true)
  let preview = RegionMarkPreview(marks: [], source: nil, focus: nil, draft: nil)
  let overlay = RegionFrozenOverlay()
  let host = CALayer()
  host.frame = previewBounds
  let crop = CGRect(x: 40, y: 30, width: 90, height: 50)
  overlay.update(in: host, rect: crop, hover: nil, handles: false, outline: false)
  overlay.present(opening: source, still: still, on: display, selection: crop, preview: preview, scale: 1)
  let clipped = try renderPreview(host)
  let inside = (55 * 192 + 70) * 4, outside = (55 * 192 + 32) * 4
  #expect(clipped[inside + 2] == 255 && clipped[inside] == 0)
  #expect(clipped[outside] > 128 && clipped[outside + 2] == 0)
  overlay.present(opening: source, still: nil, on: display, selection: crop, preview: preview, scale: 1)
  let restored = try renderPreview(host)
  #expect(restored[inside] == 255 && restored[inside + 2] == 0)
  overlay.detach()
  #expect((host.sublayers ?? []).isEmpty)
}

@Test @MainActor func regionWindowPreviewKeepsGapsAndDropsOldDisplayLayers() throws {
  func image(_ color: CGColor) throws -> CGImage {
    let context = try previewBitmap()
    context.setFillColor(color)
    context.fill(previewBounds)
    return try #require(context.makeImage())
  }
  let opening = try image(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
  let left = try image(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
  let right = try image(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
  let display = ShotDisplay(id: 44, frame: previewBounds, quartz: previewBounds, scale: 1)
  let preview = RegionMarkPreview(marks: [], source: nil, focus: nil, draft: nil)
  let overlay = RegionFrozenOverlay()
  let host = CALayer()
  host.frame = previewBounds
  let crop = previewBounds.insetBy(dx: 20, dy: 12)
  overlay.update(in: host, rect: crop, hover: nil, handles: false, outline: false)
  defer { overlay.detach() }
  let joined = SelectionStill(image: right, canvas: previewBounds, scale: 1, window: true,
    segments: [
      .init(image: left, destination: CGRect(x: 0, y: 0, width: 84, height: 112)),
      .init(image: right, destination: CGRect(x: 108, y: 56, width: 84, height: 56)),
    ])
  overlay.present(opening: opening, still: joined, on: display, selection: crop, preview: preview, scale: 1)
  let pixels = try renderPreview(host)
  let first = (30 * 192 + 45) * 4, second = (30 * 192 + 140) * 4
  let gap = (30 * 192 + 95) * 4, lower = (88 * 192 + 140) * 4
  #expect(pixels[first + 1] == 255 && pixels[second + 2] == 255)
  #expect(pixels[gap] == 255 && pixels[lower] == 255)
  let single = SelectionStill(image: right, canvas: previewBounds, scale: 1, window: true)
  overlay.present(opening: opening, still: single, on: display, selection: crop, preview: preview, scale: 1)
  let updated = try renderPreview(host)
  #expect(updated[first + 2] == 255 && updated[first + 1] == 0)
}

@Test @MainActor func regionWindowPickerLeavesOverlapsTransparentAndRestoresTheOpening() throws {
  let layer = CALayer()
  layer.frame = previewBounds
  let picker = RegionFrozenOverlay()
  defer { picker.detach() }
  let left = CGRect(x: 12, y: 20, width: 115, height: 68)
  let right = CGRect(x: 76, y: 28, width: 95, height: 68)
  picker.pickWindows(in: layer, frames: [left, right], hover: right)
  let active = try renderPreview(layer)
  func alpha(_ pixels: [UInt8], at x: Int) -> UInt8 { pixels[(56 * 192 + x) * 4 + 3] }
  #expect((57...61).contains(alpha(active, at: 4)))
  for pixel in [32, 92, 150] { #expect(alpha(active, at: pixel) == 0) }
  picker.pickWindows(in: layer, frames: [left], hover: nil)
  let reduced = try renderPreview(layer)
  #expect(alpha(reduced, at: 92) == 0)
  #expect(alpha(reduced, at: 150) == alpha(active, at: 4))
  picker.pickWindows(in: layer, frames: [], hover: nil)
  let cleared = try renderPreview(layer)
  #expect(alpha(cleared, at: 92) == alpha(active, at: 4))

  let c = try previewBitmap()
  c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
  c.fill(previewBounds)
  let original = try #require(c.makeImage())
  let preview = RegionMarkPreview(marks: [], source: nil, focus: nil, draft: nil)
  picker.update(in: layer, rect: previewBounds, hover: nil, handles: false, outline: false)
  picker.present(opening: original, still: nil, on: nil, selection: previewBounds,
                 preview: preview, scale: 1)
  let restored = try renderPreview(layer)
  #expect(restored[(56 * 192 + 92) * 4] == 255 && alpha(restored, at: 92) == 255)
  picker.pickWindows(in: layer, frames: [right], hover: nil)
  let again = try renderPreview(layer)
  #expect(alpha(again, at: 92) == 0)
}
