import CoreGraphics

enum StatusEntry {
  // A hidden menu bar can slide offscreen vertically. Only test horizontal
  // placement and the sensor housing, not temporary menu bar visibility.
  static func fits(_ item: CGRect, screen: CGRect, left: CGRect?, right: CGRect?) -> Bool {
    func valid(_ rect: CGRect) -> Bool {
      rect.width.isFinite && rect.height.isFinite && rect.size.width > 0 && rect.size.height > 0
        && !rect.isInfinite && rect.minX.isFinite && rect.maxX.isFinite && rect.minY.isFinite
    }
    guard valid(item), valid(screen), screen.minX <= item.minX, item.maxX <= screen.maxX
    else { return false }
    if left == nil && right == nil { return true }
    guard let left, let right, valid(left), valid(right),
      screen.contains(left), screen.contains(right), left.maxX <= right.minX else { return false }
    return item.maxX <= left.maxX && item.minX >= left.minX
      || item.minX >= right.minX && item.maxX <= right.maxX
  }
}

// Both endpoints must still belong to the observed processes at mouse-down.
struct BarBoundary: Equatable, Sendable {
  let start: CGPoint
  let end: CGPoint
  let neighbor: Int32
}
