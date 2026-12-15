import CoreGraphics

enum CyclePointerGeometry {
  // All frames are global Quartz points. The caller supplies usable display rectangles.
  static func destination(
    window: CGRect, displays: [CGRect], pointer: CGPoint, mode: CyclePointerMode
  ) -> CGPoint? {
    guard mode != .off, valid(window), pointer.x.isFinite, pointer.y.isFinite else { return nil }
    var pointerLocated = false
    var best: (area: CGFloat, center: CGPoint, sameDisplay: Bool)?
    for display in displays where valid(display) {
      let sameDisplay = display.contains(pointer)
      if sameDisplay { pointerLocated = true }
      let visible = window.intersection(display)
      guard valid(visible) else { continue }
      let area = visible.width * visible.height
      guard area.isFinite, area > 0 else { continue }
      // Never add mirrored areas. Prefer staying on the current display for an exact
      // tie, then preserve the supplied display order.
      if let best, area < best.area || (area == best.area && (best.sameDisplay || !sameDisplay)) {
        continue
      }
      let center = CGPoint(x: visible.midX, y: visible.midY)
      guard visible.contains(center), window.contains(center), display.contains(center) else { continue }
      best = (area, center, sameDisplay)
    }
    guard let best else { return nil }
    // Menu and Dock points can fall outside every usable frame. They do not prove
    // the pointer and target are on different displays.
    if mode == .acrossDisplays && (!pointerLocated || best.sameDisplay) { return nil }
    return best.center
  }

  private static func valid(_ rect: CGRect) -> Bool {
    !rect.isNull && !rect.isInfinite && rect.size.width > 0 && rect.size.height > 0
      && rect.origin.x.isFinite && rect.origin.y.isFinite
      && rect.maxX.isFinite && rect.maxY.isFinite
      && rect.minX < rect.maxX && rect.minY < rect.maxY
  }
}
