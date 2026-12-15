import AppKit
import Testing
@testable import Qiqiao

extension ToolFocusTests {
  @Test func verticalWheelMovesPickerCardsInBothDirections() async throws {
    _ = NSApplication.shared
    let model = Model()
    for i in 0..<20 {
      let title = "sample-\(i)"
      _ = model.history.add(Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data(title.utf8)]],
        title: title, source: "Fixture", size: title.utf8.count))
    }
    let picker = ClipPicker()
    picker.present(model, target: nil)
    defer { picker.dismiss() }
    try await Task.sleep(for: .milliseconds(400))
    let panel = try #require(NSApp.windows.compactMap { $0 as? PickerPanel }.first { $0.isVisible })
    func rail(_ view: NSView) -> NSScrollView? {
      if let scroll = view as? NSScrollView, let doc = scroll.documentView,
        doc.frame.width > scroll.contentSize.width + 100 { return scroll }
      for subview in view.subviews {
        if let found = rail(subview) { return found }
      }
      return nil
    }
    let content = try #require(panel.contentView)
    let scroll = try #require(rail(content))
    let rect = scroll.convert(scroll.bounds, to: nil)
    let point = NSPoint(x: rect.midX, y: rect.midY)
    func wheel(_ lines: Int32) throws {
      let event = FixtureWheel()
      event.host = panel
      event.point = point
      event.lines = CGFloat(lines)
      NSApp.sendEvent(event)
    }
    let initial = scroll.contentView.bounds.minX
    try wheel(-3)
    try await Task.sleep(for: .milliseconds(250))
    let moved = scroll.contentView.bounds.minX
    #expect(moved > initial)
    try wheel(3)
    try await Task.sleep(for: .milliseconds(250))
    #expect(scroll.contentView.bounds.minX < moved)
  }
}

private final class FixtureWheel: NSEvent, @unchecked Sendable {
  weak var host: NSWindow?
  var point = NSPoint.zero
  var lines: CGFloat = 0
  override var window: NSWindow? { host }
  override var locationInWindow: NSPoint { point }
  override var type: NSEvent.EventType { .scrollWheel }
  override var modifierFlags: NSEvent.ModifierFlags { [] }
  override var scrollingDeltaX: CGFloat { 0 }
  override var scrollingDeltaY: CGFloat { lines }
  override var deltaX: CGFloat { 0 }
  override var deltaY: CGFloat { lines }
  override var hasPreciseScrollingDeltas: Bool { false }
  override var phase: NSEvent.Phase { [] }
  override var momentumPhase: NSEvent.Phase { [] }
}
