import SwiftUI

// Preserve AppKit's text selection, input methods, keyboard navigation and scroll tracking.
final class DraftScroller: NSScroller {
  override class var isCompatibleWithOverlayScrollers: Bool { false }
  override func draw(_ dirtyRect: NSRect) {
    guard knobProportion < 1, isEnabled else { return }
    let width: CGFloat = isHighlighted ? 7 : 5
    func pill(_ rect: NSRect, _ color: NSColor) {
      let rail = NSRect(x: bounds.midX - width / 2, y: rect.minY, width: width, height: rect.height)
      color.setFill()
      NSBezierPath(roundedRect: rail, xRadius: width / 2, yRadius: width / 2).fill()
    }
    pill(rect(for: .knobSlot), NSColor(Color.clayDetail).withAlphaComponent(0.08))
    let increased = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    pill(
      rect(for: .knob),
      isHighlighted
        ? NSColor(Color.honey) : NSColor(Color.clayScrollThumb(increased: increased)))
  }
}

struct DraftEditor: NSViewRepresentable {
  @Binding var text: String
  let title: String
  let close: () -> Void
  var selection: NSRange?
  var remember: ((NSRange) -> Void)?
  @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
    var text: Binding<String>
    let undo = UndoManager()
    let close: () -> Void
    var remember: ((NSRange) -> Void)?
    init(_ text: Binding<String>, close: @escaping () -> Void) {
      self.text = text
      self.close = close
      undo.levelsOfUndo = 40
    }
    func undoManager(for view: NSTextView) -> UndoManager? { undo }
    func textViewDidChangeSelection(_ notification: Notification) {
      guard let editor = notification.object as? NSTextView, !editor.hasMarkedText() else { return }
      remember?(editor.selectedRange())
    }
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      guard selector == #selector(NSResponder.cancelOperation(_:)), !textView.hasMarkedText()
      else { return false }
      close()
      return true
    }
    func textDidChange(_ notification: Notification) {
      guard let editor = notification.object as? NSTextView else { return }
      text.wrappedValue = editor.string
    }
  }
  func makeCoordinator() -> Coordinator {
    let coordinator = Coordinator($text, close: close)
    coordinator.remember = remember
    return coordinator
  }
  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSTextView.scrollableTextView()
    scroll.borderType = .noBorder
    scroll.drawsBackground = false
    scroll.scrollerStyle = .legacy
    scroll.verticalScroller = DraftScroller(frame: NSRect(x: 0, y: 0, width: 15, height: 88))
    scroll.autohidesScrollers = true
    scroll.hasVerticalScroller = true
    if let editor = scroll.documentView as? NSTextView {
      editor.isRichText = false
      editor.importsGraphics = false
      editor.allowsUndo = true
      editor.isAutomaticSpellingCorrectionEnabled = false
      editor.isAutomaticQuoteSubstitutionEnabled = false
      editor.isAutomaticDashSubstitutionEnabled = false
      editor.drawsBackground = false
      editor.font = .systemFont(ofSize: 14)
      editor.textColor = NSColor(Color.ink)
      editor.setAccessibilityLabel(title)
      editor.string = text
      if let selection, Range(selection, in: editor.string) != nil {
        editor.setSelectedRange(selection)
        editor.scrollRangeToVisible(selection)
      }
      editor.delegate = context.coordinator
      DispatchQueue.main.async { [weak editor] in
        guard let editor else { return }
        editor.window?.makeFirstResponder(editor)
      }
    }
    return scroll
  }
  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.text = $text
    guard let editor = scroll.documentView as? NSTextView,
      !editor.hasMarkedText(), !editor.string.utf8.elementsEqual(text.utf8)
    else { return }
    editor.string = text
    context.coordinator.undo.removeAllActions()
    editor.scrollToBeginningOfDocument(nil)
  }
}
