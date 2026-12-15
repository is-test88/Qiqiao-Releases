import AppKit
import Testing

@testable import Qiqiao

// Detached views and local events only. Neither a window server query nor a screen capture.
@MainActor private final class MultiProbe {
  let view = RegionView(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
  let front = WindowSurface(
    number: 7, pid: 1, bounds: CGRect(x: 90, y: 90, width: 260, height: 210))
  let back = WindowSurface(
    number: 9, pid: 2, bounds: CGRect(x: 200, y: 130, width: 320, height: 210))
  let overlap = CGPoint(x: 260, y: 200)
  let edge = CGPoint(x: 420, y: 220)
  var confirmed = [[CGWindowID]]()
  var cancelled = 0
  var picker = 0
  var regions = [CGRect]()

  init(only: Bool = false, reselect: Bool = false) {
    let screen = ShotDisplay(id: 1, frame: view.bounds, quartz: view.bounds, scale: 2)
    view.configureCapture(on: screen, previous: nil, options: ShotOptions(), reselect: reselect) {
      [weak self] in self?.picker += 1
    }
    view.windowsOnly = only
    view.windowTargets = [front, back]
    view.suggestions = view.windowTargets.map(\.bounds)
    view.toggleWindow = { [weak view] id in
      guard let view else { return }
      if view.chosenWindows.contains(id) {
        view.chosenWindows.removeAll { $0 == id }
      } else {
        view.chosenWindows.append(id)
      }
    }
    view.confirmWindows = { [weak self] in
      guard let self else { return }
      self.confirmed.append(self.view.chosenWindows)
    }
    view.cancelled = { [weak self] in self?.cancelled += 1 }
    view.selected = { [weak self] rect in self?.regions.append(rect) }
  }

  func key(_ code: UInt16, shift: Bool = false, text: String = "") throws {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [], timestamp: 0,
        windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
        isARepeat: false, keyCode: code))
    view.keyDown(with: event)
  }

  func click(_ point: CGPoint, shift: Bool = false, end: CGPoint? = nil) throws {
    func event(_ type: NSEvent.EventType, _ p: CGPoint) throws -> NSEvent {
      try #require(
        NSEvent.mouseEvent(
          with: type, location: p, modifierFlags: shift ? .shift : [], timestamp: 0,
          windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
    }
    view.mouseDown(with: try event(.leftMouseDown, point))
    if let end { view.mouseDragged(with: try event(.leftMouseDragged, end)) }
    view.mouseUp(with: try event(.leftMouseUp, end ?? point))
  }
}

@MainActor @Test func multiFrontmostOrderAndCrossScreenUndo() throws {
  let p = MultiProbe()
  try p.click(p.overlap, shift: true, end: p.edge)
  try p.click(.zero, shift: true)
  #expect(p.view.chosenWindows.isEmpty && p.view.rect.isEmpty)
  try p.click(p.overlap, shift: true)
  try p.click(p.edge)
  try p.click(p.edge, end: .zero)
  #expect(p.view.chosenWindows == [7] && p.view.rect.isEmpty)
  try p.click(p.edge, shift: true)
  try p.click(p.overlap, shift: true)
  #expect(p.view.chosenWindows == [9])
  p.view.chosenWindows = [9, 7, 42]
  #expect(p.view.selectionHint.contains("可能包含被遮挡内容"))
  try p.key(51)
  try p.key(36)
  #expect(p.confirmed == [[9, 7]] && p.regions.isEmpty)
  try p.key(53)
  #expect(p.cancelled == 1)
}

@MainActor @Test func multiDedicatedKeyboardAndPointer() throws {
  let p = MultiProbe(only: true)
  try p.key(3, text: "f")
  try p.key(49)
  try p.key(36)
  try p.click(.zero, end: p.edge)
  #expect(p.view.rect.isEmpty && p.picker == 0 && p.confirmed.isEmpty)
  #expect(!p.view.accessibilityPerformPress())
  try p.key(48, shift: true)
  try p.key(49)
  try p.key(48)
  try p.key(49)
  #expect(p.view.chosenWindows == [9, 7])
  #expect(p.view.accessibilityPerformPress())
  #expect(p.confirmed == [[9, 7]])
  try p.click(p.overlap)
  try p.key(76)
  #expect(p.confirmed.last == [9])
  p.view.windowTargets = []
  try p.key(48)
  try p.key(49)
  #expect(p.view.chosenWindows == [9])
  try p.key(51)
  try p.key(53)
  #expect(p.view.chosenWindows.isEmpty && p.cancelled == 1)
}

@MainActor @Test func multiPreservesRegionAndReselectGestures() throws {
  let p = MultiProbe()
  try p.key(49)
  try p.click(p.overlap)
  try p.key(124, shift: true)
  #expect(p.picker == 1 && p.view.rect == p.front.bounds.offsetBy(dx: 5, dy: 0))
  try p.click(p.overlap, shift: true)
  try p.key(36)
  #expect(p.view.chosenWindows.isEmpty && p.regions == [p.view.rect])
  p.view.rect = .zero
  p.view.fixedPixels = CGSize(width: 240, height: 180)
  try p.click(p.overlap, shift: true)
  #expect(p.view.rect.size == CGSize(width: 120, height: 90) && p.view.chosenWindows.isEmpty)
  let reselect = MultiProbe(reselect: true)
  try reselect.click(reselect.overlap, shift: true)
  #expect(reselect.view.rect == reselect.front.bounds && reselect.view.chosenWindows.isEmpty)
}

@MainActor @Test func multiOverlapIsUnshadedAndNarrowScreensRender() throws {
  let p = MultiProbe(only: true)
  p.view.chosenWindows = [71, 9, 7]
  let bitmap = try #require(
    NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 400, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0))
  let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
  NSGraphicsContext.saveGraphicsState()
  defer { NSGraphicsContext.restoreGraphicsState() }
  NSGraphicsContext.current = context
  NSColor.white.setFill()
  p.view.bounds.fill()
  p.view.draw(p.view.bounds)
  let overlap = try #require(bitmap.colorAt(x: 260, y: 200))
  let outside = try #require(bitmap.colorAt(x: 30, y: 200))
  #expect(overlap.redComponent == 1 && outside.redComponent < 1)
  p.view.frame.size = CGSize(width: 220, height: 190)
  p.view.draw(p.view.bounds)
  #expect(p.view.selectionHint.contains("已选 3 个窗口"))
}

@MainActor @Test func multiRechecksMouseReleaseAndSpaceFollowsPointer() throws {
  let p = MultiProbe(only: true)
  var checked: CGWindowID?
  p.view.verifyWindowHit = { id, point in
    checked = id
    return point != p.overlap
  }
  try p.click(p.overlap)
  #expect(checked == 7 && p.view.chosenWindows.isEmpty)
  let move = try #require(
    NSEvent.mouseEvent(
      with: .mouseMoved, location: p.edge, modifierFlags: [], timestamp: 0,
      windowNumber: 0, context: nil, eventNumber: 2, clickCount: 0, pressure: 0))
  p.view.mouseMoved(with: move)
  try p.key(49)
  #expect(p.view.chosenWindows == [9])
}

@MainActor @Test func regionHoverClickAndDragStayDistinct() throws {
  let p = MultiProbe()
  p.view.updateHover(at: p.edge, flags: [])
  #expect(p.view.hover == p.back.bounds)
  p.view.updateHover(at: p.overlap, flags: [])
  #expect(p.view.hover == p.front.bounds && p.view.rect.isEmpty)
  try p.click(p.overlap, end: CGPoint(x: 262, y: 201))
  #expect(p.view.rect == p.front.bounds && p.view.snappedIndex == 0 && p.view.hover == nil)
  try p.key(124)
  #expect(p.view.snappedIndex == nil)
  p.view.rect = .zero
  try p.click(p.overlap, end: CGPoint(x: 302, y: 227))
  #expect(p.view.rect == CGRect(x: 260, y: 200, width: 42, height: 27))
  #expect(p.view.snappedIndex == nil)
}
