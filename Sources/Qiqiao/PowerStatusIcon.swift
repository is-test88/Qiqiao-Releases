import AppKit

@MainActor enum PowerStatusIcon {
  // Keep the three folds of the clay bird separate even on a 1× menu bar.
  static func bird(label: String, collapsed: Bool) -> NSImage {
    let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
      guard let context = NSGraphicsContext.current?.cgContext else { return false }
      context.saveGState()
      defer { context.restoreGState() }
      context.setFillColor(CGColor(gray: 0, alpha: 1))
      context.setStrokeColor(CGColor(gray: 0, alpha: 1))
      context.setLineJoin(.round)
      context.setLineWidth(1)
      if collapsed {
        context.fillEllipse(in: CGRect(x: 1.5, y: 12, width: 4.5, height: 4.5))
      }
      func fold(_ vertices: [CGPoint]) {
        context.addLines(between: vertices)
        context.closePath()
        context.drawPath(using: .fillStroke)
      }
      fold([CGPoint(x: 1.5, y: 4.5), CGPoint(x: 5.75, y: 8.75), CGPoint(x: 10, y: 4.5)])
      fold([CGPoint(x: 8.25, y: 9.25), CGPoint(x: 15.5, y: 9.25), CGPoint(x: 15.5, y: 2)])
      fold([
        CGPoint(x: 8.5, y: 11.5), CGPoint(x: 14, y: 17),
        CGPoint(x: 18.5, y: 12.5), CGPoint(x: 17.5, y: 11.5),
      ])
      return true
    }
    image.isTemplate = true
    image.accessibilityDescription = label
    return image
  }

}

// Keep the status button template-tinted by macOS. A separate indicator can
// carry color without repainting the folds or intercepting clicks and drops.
@MainActor final class WakeIndicator: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func update(on button: NSButton, active: Bool, colored: Bool) {
    guard active else { removeFromSuperview(); return }
    if superview !== button {
      removeFromSuperview()
      translatesAutoresizingMaskIntoConstraints = false
      button.addSubview(self)
      NSLayoutConstraint.activate([
        widthAnchor.constraint(equalToConstant: 6),
        heightAnchor.constraint(equalToConstant: 6),
        centerXAnchor.constraint(equalTo: button.centerXAnchor, constant: 8.5),
        bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -3)
      ])
    }
    wantsLayer = true
    layer?.cornerRadius = 3
    layer?.borderWidth = 0.75
    layer?.borderColor = NSColor.black.withAlphaComponent(0.65).cgColor
    layer?.backgroundColor = (colored ? NSColor(srgbRed: 1, green: 0.61, blue: 0.11, alpha: 1) : .white).cgColor
  }
}
