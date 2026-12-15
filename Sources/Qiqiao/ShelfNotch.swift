import CoreGraphics
import Foundation

struct ShelfNotch {
  private var screen: CGRect?
  private var zone: CGRect?
  private var entered: TimeInterval = 0
  private var last: TimeInterval = 0

  mutating func sample(
    _ point: CGPoint, frame: CGRect, left: CGRect?, right: CGRect?, time: TimeInterval
  ) -> Bool {
    // Use the actual gap between the two unobscured areas in screen coordinates.
    // An ordinary display has no such areas. Never guess from the display's center.
    guard time.isFinite, time >= 0, let left, let right,
      Self.valid(frame), Self.valid(left), Self.valid(right),
      frame.contains(left), frame.contains(right),
      left.maxY == frame.maxY, right.maxY == frame.maxY,
      left.minY == right.minY, left.minY > frame.minY, left.maxX < right.minX,
      (left.maxX...right.minX).contains(point.x),
      (max(frame.minY, left.minY - 24)...frame.maxY).contains(point.y)
    else {
      self = Self()
      return false
    }
    let gap = CGRect(
      x: left.maxX, y: left.minY, width: right.minX - left.maxX, height: left.height)
    if screen != frame || zone != gap || time < last || time > last + 0.18 {
      entered = time
    }
    screen = frame
    zone = gap
    last = time
    return time >= entered + 0.18
  }

  private static func valid(_ rect: CGRect) -> Bool {
    !rect.isInfinite && rect.size.width > 0 && rect.size.height > 0
      && rect.minX.isFinite && rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite
  }
}
