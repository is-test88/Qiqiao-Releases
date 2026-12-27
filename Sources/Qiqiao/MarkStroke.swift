import Foundation

/// A single immutable origin for drag, modifier changes and mouse-up. Pen samples
/// accumulate, but every other preview is rebuilt from the original mark.
struct MarkStroke {
  let start: CGPoint
  let source: Mark
  let moving: Bool
  let duplicate: Bool
  let handle: Int?
  let pixelsPerPoint: CGFloat
  private(set) var point: CGPoint
  private(set) var live: Mark

  init(_ mark: Mark, at start: CGPoint, pixelsPerPoint: CGFloat, moving: Bool = false,
       duplicate: Bool = false, handle: Int? = nil) {
    self.start = start
    self.point = start
    self.source = mark
    self.live = mark
    self.pixelsPerPoint = pixelsPerPoint
    self.moving = moving
    self.duplicate = moving && duplicate
    self.handle = duplicate ? nil : handle
  }

  var clicked: Bool { hypot(point.x - start.x, point.y - start.y) <= 3 * pixelsPerPoint }

  mutating func update(_ point: CGPoint, size: CGSize, constrained: Bool) {
    self.point = point
    if moving {
      let delta = CGSize(width: point.x - start.x, height: point.y - start.y)
      live = source.adjusted(delta, size: size, handle: handle, constrained: constrained)
    } else {
      if source.ink != .pen { live = source }
      live.extendStroke(to: point, in: size, constrained: constrained)
    }
  }
}
