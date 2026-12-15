import AppKit
import Testing

@testable import Qiqiao

@MainActor
@Test func clipPanelRoutesOnlyLocalNonEditingCommands() throws {
  _ = NSApplication.shared
  let panel = Popup(
    contentRect: NSRect(x: 0, y: 0, width: 180, height: 120),
    styleMask: [.borderless], backing: .buffered, defer: false)
  let endpoint = ClipCommandBridge.Endpoint(frame: panel.contentRect(forFrameRect: panel.frame))
  let content = try #require(panel.contentView)
  content.addSubview(endpoint)
  #expect(panel.clipCommands === endpoint)
  var calls = [ClipPanelKey]()
  endpoint.perform = {
    calls.append($0)
    return true
  }
  func event(_ flags: NSEvent.ModifierFlags, repeating: Bool = false, other: Bool = false) throws
    -> NSEvent
  {
    try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: other ? 0 : panel.windowNumber, context: nil, characters: "1",
        charactersIgnoringModifiers: "1", isARepeat: repeating, keyCode: 18))
  }
  let key = try event(.command)
  #expect(endpoint.route(key, in: panel))
  endpoint.quick = true
  #expect(endpoint.route(key, in: panel))
  let plain = try event([.command, .shift])
  #expect(endpoint.route(plain, in: panel))
  for ignored in try [
    event(.command, repeating: true), event(.command, other: true),
    event([.command, .function]), event([.command, .help]),
    event([.command, .option]), event([.command, .control]), event([]),
  ] {
    #expect(!endpoint.route(ignored, in: panel))
  }
  let left = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.command, .function, .numericPad],
      timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\u{F702}",
      charactersIgnoringModifiers: "\u{F702}", isARepeat: false, keyCode: 123))
  #expect(endpoint.route(left, in: panel))
  let editor = NSTextView(frame: .zero)
  content.addSubview(editor)
  #expect(panel.makeFirstResponder(editor))
  #expect(!endpoint.route(key, in: panel))
  panel.makeFirstResponder(nil)
  endpoint.isHidden = true
  #expect(!endpoint.route(key, in: panel))
  endpoint.removeFromSuperview()
  #expect(!endpoint.route(key, in: panel))
  #expect(calls == [.board(1), .quick(1, plain: false), .quick(1, plain: true), .stepBoard(-1)])
}
