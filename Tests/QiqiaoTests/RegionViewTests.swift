import AppKit
import Testing

@testable import Qiqiao

private let canvas = CGRect(x: 0, y: 0, width: 800, height: 500)
private let testRegion = CGRect(x: 20, y: 40, width: 300, height: 100)

@Test func resizeHandlesAnchorOppositeSidesAndClamp() {
  let grid = RegionGrid(bounds: canvas, scale: 2)
  let handles = RegionGrid.handles(testRegion)
  #expect(handles.count == 8)
  for h in handles {
    let hit = RegionGrid.Gesture.hit(h.point, in: testRegion)
    let r = grid.drag(
      hit, original: testRegion, start: h.point,
      end: CGPoint(x: h.point.x + 0.6, y: h.point.y - 0.4), minimum: 0.5)
    #expect(r.minX == testRegion.minX + (h.x < 0 ? 0.5 : 0))
    #expect(r.maxX == testRegion.maxX + (h.x > 0 ? 0.5 : 0))
    #expect(r.minY == testRegion.minY - (h.y < 0 ? 0.5 : 0))
    #expect(r.maxY == testRegion.maxY - (h.y > 0 ? 0.5 : 0))
    for point in [CGPoint(x: 900, y: -100), CGPoint(x: -20, y: 600)] {
      let r = grid.drag(hit, original: testRegion, start: h.point, end: point, minimum: 0.5)
      #expect(canvas.contains(r) && r.width >= 0.5 && r.height >= 0.5)
    }
  }
}

@Test func regionFixedPixelsAndFrontmostCandidate() throws {
  let grid = RegionGrid(bounds: canvas, scale: 2)
  let frame = try #require(grid.fixed(CGSize(width: 401, height: 201), at: CGPoint(x: -2, y: 499)))
  #expect(frame == CGRect(x: 0, y: 399.5, width: 200.5, height: 100.5))
  #expect(grid.fixed(CGSize(width: 1601, height: 500), at: .zero) == nil)
  #expect(grid.move(frame, x: 900, y: -900) == CGRect(x: 599.5, y: 0, width: 200.5, height: 100.5))
  let partlyOff = CGRect(x: -50, y: 0, width: 100, height: 200)
  let point = CGPoint(x: 40, y: 70)
  #expect(grid.candidate([partlyOff, testRegion], at: point) == partlyOff.intersection(canvas))
  #expect(grid.candidate([testRegion, partlyOff], at: point) == testRegion)
  #expect(grid.candidate([testRegion], at: .zero) == nil)
}

// Local, detached view. No system input or screen access.
@Test @MainActor func regionEditorConfirmsOnlyExplicitly() throws {
  let v = RegionView(frame: canvas)
  var selected: [CGRect] = []
  var cancelled = 0
  var picked = 0
  v.selected = { selected.append($0) }
  v.cancelled = { cancelled += 1 }
  v.windowPicker = { picked += 1 }
  func key(_ code: UInt16, _ text: String = "", shift: Bool = false) throws {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero,
        modifierFlags: shift ? .shift : [], timestamp: 0, windowNumber: 0, context: nil,
        characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    v.keyDown(with: event)
  }
  func drag(_ a: CGPoint, _ b: CGPoint) throws {
    func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
      try #require(
        NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
          context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
    }
    v.mouseDown(with: try mouse(.leftMouseDown, a))
    v.mouseUp(with: try mouse(.leftMouseUp, b))
  }
  try drag(CGPoint(x: 320, y: 140), CGPoint(x: 20, y: 40))
  #expect(selected == [testRegion])
  v.rect = .zero
  v.minimum = 0.5
  v.pixelScale = 2
  v.editingEnabled = true
  v.previous = testRegion
  v.suggestions = [testRegion, canvas]
  let a = CGPoint(x: 60, y: 60)
  try drag(a, a)
  #expect(v.rect == testRegion)
  try drag(CGPoint(x: 480.4, y: 360.2), CGPoint(x: 400, y: 300))
  #expect(v.rect == CGRect(x: 400, y: 300, width: 80.5, height: 60))
  try key(124)
  try key(125, shift: true)
  #expect(v.rect.origin == CGPoint(x: 400.5, y: 295))
  try key(3, "f")
  #expect(v.rect == canvas)
  try key(15, "r")
  #expect(v.rect == testRegion)
  #expect(selected.count == 1)
  try key(36)
  #expect(selected == [testRegion, testRegion])
  try key(53)
  try key(49, " ")
  #expect(cancelled == 1 && picked == 1)
  v.rect = .zero
  v.fixedPixels = CGSize(width: 120, height: 80)
  try drag(a, CGPoint(x: 30, y: 40))
  #expect(v.rect == CGRect(x: 0, y: 20, width: 60, height: 40))
  #expect(v.accessibilityPerformPress())
  #expect(selected.last == v.rect)
}

@MainActor @Test func selectionOverlayShadesOnlyOutsideTheFrame() throws {
  let bitmap = try #require(
    NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 716,
      pixelsHigh: 466, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
  let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
  NSGraphicsContext.saveGraphicsState()
  defer { NSGraphicsContext.restoreGraphicsState() }
  NSGraphicsContext.current = context
  let view = RegionView(frame: CGRect(x: 0, y: 0, width: 716, height: 466))
  view.editingEnabled = true
  view.pixelScale = 2
  view.rect = CGRect(x: 118.5, y: 122, width: 476.5, height: 224)
  NSColor.white.setFill()
  view.bounds.fill()
  view.draw(view.bounds)
  let center = try #require(bitmap.colorAt(x: 350, y: 233))
  let edge = try #require(bitmap.colorAt(x: 50, y: 233))
  #expect(center.alphaComponent == 1 && center.redComponent == 1)
  #expect(edge.alphaComponent == 1 && edge.redComponent < center.redComponent)
  NSColor.clear.setFill()
  view.bounds.fill(using: .copy)
  view.draw(view.bounds)
  let hit = try #require(bitmap.colorAt(x: 350, y: 233))
  #expect(hit.alphaComponent > 0 && hit.alphaComponent < 0.01)
}
