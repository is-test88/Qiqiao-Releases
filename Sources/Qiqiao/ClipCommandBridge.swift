import SwiftUI

// Only the hosting panel routes commands. No application-wide keyboard monitor.
struct ClipCommandBridge: NSViewRepresentable {
  var quick: Bool
  var perform: (ClipPanelKey) -> Bool

  final class Endpoint: NSView {
    var quick = false
    var perform: ((ClipPanelKey) -> Bool)?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      (window as? Popup)?.clipCommands = self
    }

    func route(_ event: NSEvent, in panel: Popup) -> Bool {
      guard window === panel, event.window === panel, event.type == .keyDown,
        !isHiddenOrHasHiddenAncestor, panel.attachedSheet == nil, NSApp.modalWindow == nil,
        !(panel.firstResponder is NSTextView), !(panel.firstResponder is NSTextField),
        let characters = event.charactersIgnoringModifiers, characters.count == 1,
        let character = characters.first
      else { return false }
      let flags = event.modifierFlags
      guard flags.contains(.command), !flags.contains(.control), !flags.contains(.option) else {
        return false
      }
      let arrows: [KeyEquivalent] = [.upArrow, .downArrow, .leftArrow, .rightArrow]
      guard !flags.contains(.help),
        !flags.contains(.function) || arrows.contains(KeyEquivalent(character)) else { return false }
      var modifiers: EventModifiers = .command
      if flags.contains(.shift) { modifiers.insert(.shift) }
      if flags.contains(.numericPad) { modifiers.insert(.numericPad) }
      guard
        let command = ClipPanelKey.resolve(
          KeyEquivalent(character), modifiers: modifiers,
          repeating: event.isARepeat, quick: quick)
      else { return false }
      return perform?(command) == true
    }
  }

  func makeNSView(context: Context) -> Endpoint { Endpoint() }
  func updateNSView(_ view: Endpoint, context: Context) {
    view.quick = quick
    view.perform = perform
  }
  static func dismantleNSView(_ view: Endpoint, coordinator: ()) { view.perform = nil }
}
