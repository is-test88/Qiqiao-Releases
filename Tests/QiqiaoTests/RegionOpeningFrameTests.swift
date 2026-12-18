import AppKit
import Testing

@testable import Qiqiao

private let canvas = CGRect(x: 0, y: 0, width: 800, height: 500)
private let testRegion = CGRect(x: 20, y: 40, width: 300, height: 100)

private func redFrame() -> CGImage {
  let context = CGContext(
    data: nil, width: 800, height: 500, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: 800, height: 500))
  return context.makeImage()!
}

// Local, detached view. The screen is replaced by a solid frame; no system
// input or screen access.
@MainActor private func openingView() -> (RegionView, reads: () -> Int) {
  let view = RegionView(frame: canvas)
  view.stillDisplay = ShotDisplay(id: 1, frame: canvas, quartz: canvas, scale: 1)
  var reads = 0
  view.freeze = { _ in
    reads += 1
    return SelectionStill(image: redFrame(), canvas: canvas, scale: 1, window: false)
  }
  return (view, { reads })
}

@Test @MainActor func regionReadsTheOpeningFrameBeforeAnySelection() async throws {
  let (view, reads) = openingView()
  #expect(!view.awaitsOpeningFrame)
  view.freezeOpeningFrame()
  // Until the frame is read the panel must not take the pointer or key focus.
  #expect(view.awaitsOpeningFrame && reads() == 0)
  try await Task.sleep(for: .milliseconds(60))
  #expect(!view.awaitsOpeningFrame && reads() == 1)
}

@Test @MainActor func regionSelectionKeepsTheOpeningFrame() async throws {
  let (view, reads) = openingView()
  view.freezeOpeningFrame()
  try await Task.sleep(for: .milliseconds(60))
  view.rect = testRegion
  try await Task.sleep(for: .milliseconds(30))
  // No second read: by now the live screen no longer has the tooltip the
  // user saw at the hotkey. The output is cropped from the opening frame.
  #expect(reads() == 1)
  #expect(view.stillTask != nil)
}

@Test @MainActor func regionDrawsTheOpeningFrameOutsideTheSelection() async throws {
  let (view, _) = openingView()
  view.freezeOpeningFrame()
  try await Task.sleep(for: .milliseconds(60))
  view.rect = testRegion
  let bitmap = try #require(
    NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 500, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
  view.displayIgnoringOpacity(view.bounds, in: NSGraphicsContext.current!)
  NSGraphicsContext.restoreGraphicsState()
  // A point far from the selection shows the frozen frame, not the live screen.
  let outside = try #require(bitmap.colorAt(x: 700, y: 450))
  #expect(outside.redComponent > 0.5 && outside.greenComponent < 0.2 && outside.blueComponent < 0.05)
}

@Test @MainActor func regionNeverStaysInertWhenTheOpeningFrameIsSlow() async throws {
  let (view, _) = openingView()
  var opened = 0
  view.openingFrameRead = { opened += 1 }
  view.freezeOpeningFrame()
  view.openingFrameTimedOut()
  #expect(!view.awaitsOpeningFrame && opened == 1)
  // A frame that arrives later does not hand control over a second time.
  try await Task.sleep(for: .milliseconds(60))
  #expect(opened == 1)
}

@Test @MainActor func regionClipsSnappedWindowShadowToTheSelection() async throws {
  _ = NSApplication.shared
  let view = RegionView(frame: canvas)
  view.editingEnabled = true
  view.stillDisplay = ShotDisplay(id: 1, frame: canvas, quartz: canvas, scale: 1)
  view.suggestions = [testRegion]
  let blue = {
    let context = CGContext(
      data: nil, width: 360, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 360, height: 180))
    return context.makeImage()!
  }()
  let shadowQuartz = CGRect(x: 0, y: 320, width: 360, height: 180)
  view.freeze = { index in
    if index == 0 {
      return SelectionStill(image: blue, canvas: shadowQuartz, scale: 1, window: true)
    }
    return SelectionStill(image: redFrame(), canvas: canvas, scale: 1, window: false)
  }
  view.freezeOpeningFrame()
  try await Task.sleep(for: .milliseconds(60))
  let down = try #require(NSEvent.mouseEvent(
    with: .leftMouseDown, location: CGPoint(x: 100, y: 80), modifierFlags: [],
    timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
  let up = try #require(NSEvent.mouseEvent(
    with: .leftMouseUp, location: CGPoint(x: 100, y: 80), modifierFlags: [],
    timestamp: 0, windowNumber: 0, context: nil, eventNumber: 2, clickCount: 1, pressure: 1))
  view.mouseDown(with: down)
  view.mouseUp(with: up)
  try await Task.sleep(for: .milliseconds(60))
  #expect(view.snappedIndex == 0 && view.rect == testRegion)

  let bitmap = try #require(
    NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 500, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
  view.displayIgnoringOpacity(view.bounds, in: NSGraphicsContext.current!)
  NSGraphicsContext.restoreGraphicsState()

  // Inside testRegion (x: 170, y_appkit: 90 -> y_bitmap: 409) shows the snapped window frame (blue).
  let inside = try #require(bitmap.colorAt(x: 170, y: 409))
  #expect(inside.blueComponent > 0.8 && inside.redComponent < 0.1)
  // Outside testRegion within the 40pt shadow margin (x: 340, y_appkit: 90 -> y_bitmap: 409)
  // must stay on the shaded red opening frame rather than leaking the snapped window shadow.
  let shadowMargin = try #require(bitmap.colorAt(x: 340, y: 409))
  #expect(shadowMargin.redComponent > 0.5 && shadowMargin.blueComponent < 0.05)
}

@Test @MainActor func regionDiscardStillClearsOpeningFrameWhenRequested() async throws {
  let (view, reads) = openingView()
  view.freezeOpeningFrame()
  try await Task.sleep(for: .milliseconds(60))
  #expect(reads() == 1)
  view.discardStill(keepOpening: false)
  #expect(!view.awaitsOpeningFrame)
  view.freezeOpeningFrame()
  try await Task.sleep(for: .milliseconds(60))
  #expect(reads() == 2)
}
