import AppKit
import Testing

@testable import Qiqiao

// Real key windows compete with one another. Run explicitly on an unlocked
// desktop, serially, with synthetic content and no system clipboard writes.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["QIQIAO_TOOL_FOCUS"] == "1"))
@MainActor struct ToolFocusTests {
  @Test func pickerAcceptsFirstDigit() async throws {
    _ = NSApplication.shared
    let picker = ClipPicker()
    picker.present(Model(), target: nil)
    defer { picker.dismiss() }
    try await Task.sleep(for: .milliseconds(150))
    let panels = NSApp.windows.compactMap { $0 as? PickerPanel }.filter { $0.isVisible }
    let panel = try #require(panels.first)
    let session = try #require(panel.session)
    try #require(panel.isKeyWindow)
    func press(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
      panel.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: text,
        charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
    }
    try press("9", 25)
    try await Task.sleep(for: .milliseconds(50))
    #expect(session.query == "9")
    try press("f", 3, .command)
    #expect(session.work == nil)
    try press("f", 3, .command)
    #expect(session.work != nil)
  }

  @Test func editorAcceptsKeyboardWithoutClick() async throws {
    _ = NSApplication.shared
    let model = Model()
    let context = try #require(CGContext(data: nil, width: 300, height: 180, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    model.edit(try #require(context.makeImage()), tool: .number)
    let window = try #require(model.editing)
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(300))
    try #require(window.isKeyWindow)
    for code: CGKeyCode in [21, 53] {
      let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
      key.flags = []
      let event = try #require(NSEvent(cgEvent: key))
      #expect(window.performKeyEquivalent(with: event))
    }
    #expect(model.editing == nil)
  }
}
