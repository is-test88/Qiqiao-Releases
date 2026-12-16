import AppKit

// Screen coordinates in points. Keep the preview out of the scroll path and off the controls.
struct ScrollPreviewPlacement {
  let frame: CGRect
  init(selection: CGRect, screen: CGRect, controls: CGRect, aspect: CGFloat) {
    let safe = screen.insetBy(dx: 10, dy: 10)
    let right = safe.maxX - selection.maxX - 12
    let left = selection.minX - safe.minX - 12
    let limit = min(196, max(132, max(left, right)))
    var width = limit
    var x = right >= width || right >= left ? min(safe.maxX - width, selection.maxX + 12)
      : max(safe.minX, selection.minX - 12 - width)
    var top = safe.maxY
    var bottom = safe.minY
    if controls.maxX + 8 > x && controls.minX - 8 < x + width {
      if controls.midY > safe.midY { top = controls.minY - 8 }
      else { bottom = controls.maxY + 8 }
    }
    let available = max(1, top - bottom)
    let height = min(available, 640, width * aspect)
    width = height / aspect
    if x < selection.minX { x += limit - width }
    let anchor = min(top, max(selection.maxY, bottom + height))
    frame = CGRect(x: x, y: anchor - height, width: width, height: height)
  }
}

// One layer for the current thumbnail. Do not build a new view graph for
// every stitched frame or animate between successive copies of the image.
final class ScrollPreview: NSView {
  private let viewport = CALayer()

  func mark(position: Int, rows: Int, total: Int) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    viewport.isHidden = total <= rows
    guard total > rows else { return }
    let h = min(bounds.height, max(5, bounds.height * CGFloat(rows) / CGFloat(total)))
    let fraction = CGFloat(position) / CGFloat(total - rows)
    let y = (bounds.height - h) * (isFlipped ? fraction : 1 - fraction)
    viewport.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    let layer = CALayer()
    layer.cornerRadius = 5
    layer.cornerCurve = .continuous
    layer.masksToBounds = true
    self.layer = layer
    wantsLayer = true
    viewport.borderWidth = 2
    viewport.borderColor = NSColor.systemOrange.cgColor
    viewport.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.12).cgColor
    viewport.cornerRadius = 3
    layer.addSublayer(viewport)
  }

  required init?(coder: NSCoder) { nil }

  func show(_ image: CGImage?) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer?.contents = image
    CATransaction.commit()
  }
}
