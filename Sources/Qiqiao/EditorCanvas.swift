import SwiftUI

/// Cropping changes the visible rectangle and its ink, never the backing image.
/// The stored rectangles have a top-left origin and are integral image pixels.
struct EditorCrop {
  let image: CGImage
  let rect: CGRect
  var bounds: CGRect { CGRect(x: 0, y: 0, width: image.width, height: image.height) }

  init(_ image: CGImage, rect: CGRect?) {
    self.image = image
    self.rect = rect ?? CGRect(x: 0, y: 0, width: image.width, height: image.height)
  }

  var visible: CGImage? {
    guard !rect.isEmpty, bounds.contains(rect), rect == rect.integral else { return nil }
    return rect == bounds ? image : image.cropping(to: rect)
  }

  func frame(in size: CGSize) -> CGRect {
    rect.applying(CGAffineTransform(scaleX: size.width / bounds.width, y: size.height / bounds.height))
  }

  func resized(_ handle: RegionGrid.Handle, by delta: CGPoint) -> CGRect {
    // RegionGrid expects the AppKit Y axis. Measure from the mouse-down frame,
    // so thousands of fractional movements cannot accumulate rounding error.
    func flip(_ box: CGRect) -> CGRect {
      CGRect(x: box.minX, y: bounds.maxY - box.maxY, width: box.width, height: box.height)
    }
    return flip(RegionGrid(bounds: bounds, scale: 1)
      .drag(.resize(handle), original: flip(rect), start: .zero, end: delta, minimum: 1))
  }
}

/// Fixed vertices are editing affordances only. The pending endpoint is
/// rendered by the common annotation preview and is never committed on Return.
struct EditorLineVertices: View {
  let mark: Mark
  var body: some View {
    Canvas { context, size in
      for point in mark.points {
        let center = CGPoint(x: point.x * size.width, y: point.y * size.height)
        let dot = Path(ellipseIn: CGRect(origin: center, size: .zero).insetBy(dx: -3, dy: -3))
        context.fill(dot, with: .color(Color(cgColor: mark.pigment.color)))
        context.stroke(dot, with: .color(.white), lineWidth: 1)
      }
    }
  }
}

struct EditorCanvasInput: NSViewRepresentable {
  enum Phase { case down, drag, up, hover }
  struct Pointer {
    let phase: Phase
    let point: CGPoint
    let pixelsPerPoint: CGFloat
    let modifiers: NSEvent.ModifierFlags
    let clicks: Int
  }

  let crop: EditorCrop
  let enabled: Bool
  let edges: Bool
  let tracksLine: Bool
  let pointer: (Pointer) -> Void
  let resize: (CGRect, Bool) -> Void
  let keyboard: (NSEvent) -> Bool
  let resign: () -> Void

  func makeNSView(context: Context) -> Surface { Surface() }
  static func dismantleNSView(_ view: Surface, coordinator: ()) {
    view.input = nil
  }
  func updateNSView(_ view: Surface, context: Context) {
    view.input = self
    view.needsDisplay = true
    view.window?.invalidateCursorRects(for: view)
  }

  final class Surface: NSView {
    var input: EditorCanvasInput?
    private var resizing: (RegionGrid.Handle, EditorCrop, CGPoint, CGFloat)?
    private var drawing = false
    private var hovered = false
    private var tracking: NSTrackingArea?
    private var monitor: Any?
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
      NotificationCenter.default.removeObserver(self)
      super.viewWillMove(toWindow: newWindow)
      guard let newWindow else { return }
      NotificationCenter.default.addObserver(self, selector: #selector(releaseInput),
        name: NSWindow.didResignKeyNotification, object: newWindow)
      // Only this window, and never the editor of an input field or an IME.
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) {
        [weak self] event in
        guard let self, let window = self.window, event.window === window, window.isKeyWindow else { return event }
        return self.handle(event) ? nil : event
      }
    }

    func handle(_ event: NSEvent) -> Bool {
      guard let input else { return false }
      if event.type == .keyUp, event.keyCode == 49 { return input.keyboard(event) }
      guard input.enabled, !(window?.firstResponder is NSTextView),
        !(window?.firstResponder is NSControl) else { return false }
      if event.type == .keyDown, event.keyCode == 53, resizing != nil || drawing {
        releaseInput()
        return true
      }
      return input.keyboard(event)
    }

    @objc private func releaseInput() {
      resizing = nil
      drawing = false
      input?.resign()
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: bounds,
        options: [.activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
        owner: self, userInfo: nil)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func mouseMoved(with event: NSEvent) {
      if input?.tracksLine == true { send(.hover, event) }
    }

    private var visible: CGRect {
      guard let input else { return .zero }
      let frame = input.crop.frame(in: bounds.size)
      return CGRect(x: frame.minX, y: bounds.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    override func resetCursorRects() {
      guard let input, input.enabled, input.edges else { return }
      for h in RegionGrid.handles(visible) {
        addCursorRect(h.hit.intersection(bounds),
                      cursor: .frameResize(position: h.cursor, directions: [.inward, .outward]))
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let input, input.enabled, input.edges, hovered || resizing != nil || input.crop.rect != input.crop.bounds
      else { return }
      NSColor.controlAccentColor.withAlphaComponent(0.75).setStroke()
      NSBezierPath(rect: visible.insetBy(dx: 0.5, dy: 0.5)).stroke()
      for h in RegionGrid.handles(visible) {
        let dot = NSBezierPath(ovalIn: h.hit.insetBy(dx: 2.5, dy: 2.5))
        NSColor.white.setFill()
        dot.fill()
        dot.stroke()
      }
    }

    override func mouseDown(with event: NSEvent) {
      guard let input, input.enabled, bounds.width > 0 else { return }
      let point = convert(event.locationInWindow, from: nil)
      window?.makeFirstResponder(self)
      if input.edges, case .resize(let handle) = RegionGrid.Gesture.hit(point, in: visible) {
        resizing = (handle, input.crop, point, input.crop.bounds.width / bounds.width)
        input.resize(input.crop.rect, false)
        return
      }
      guard visible.contains(point) else { return }
      drawing = true
      send(.down, event)
    }

    override func mouseDragged(with event: NSEvent) { send(.drag, event) }
    override func mouseUp(with event: NSEvent) {
      send(.up, event)
      drawing = false
      resizing = nil
    }

    private func send(_ phase: Phase, _ event: NSEvent) {
      guard let input, input.enabled, bounds.width > 0, bounds.height > 0 else { return }
      let point = convert(event.locationInWindow, from: nil)
      if let (handle, start, origin, ratio) = resizing {
        let delta = CGPoint(x: (point.x - origin.x) * ratio, y: (point.y - origin.y) * ratio)
        input.resize(start.resized(handle, by: delta), phase == .up)
        return
      }
      guard drawing || phase == .hover else { return }
      let scale = input.crop.bounds.width / bounds.width
      let pixel = CGPoint(x: (point.x - visible.minX) * scale,
                          y: (visible.maxY - point.y) * input.crop.bounds.height / bounds.height)
      input.pointer(Pointer(phase: phase, point: pixel, pixelsPerPoint: scale,
        modifiers: event.modifierFlags, clicks: phase == .down || phase == .up ? event.clickCount : 0))
    }
  }
}
