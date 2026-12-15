import CoreGraphics
import Darwin

struct WindowShotChoice {
  private let windows: [WindowSurface]
  private(set) var ids: [CGWindowID] = []

  init(windows: [WindowSurface]) {
    // Reject every instance of an ambiguous ID, even if only one row has valid geometry.
    let counts = windows.reduce(into: [CGWindowID: Int]()) { $0[$1.number, default: 0] += 1 }
    let ownPID = getpid()
    self.windows = windows.filter {
      $0.number != kCGNullWindowID && counts[$0.number] == 1
        && $0.pid > 0 && $0.pid != ownPID && Self.valid($0.bounds)
        && $0.bounds.size.width >= 16 && $0.bounds.size.height >= 16
    }
  }

  // Keep numbering in click order, but composite in the original Quartz stacking order.
  var selected: [WindowSurface] {
    let chosen = Set(ids)
    return windows.filter { chosen.contains($0.number) }
  }

  mutating func toggle(_ id: CGWindowID) {
    if let index = ids.firstIndex(of: id) {
      ids.remove(at: index)
    } else if windows.contains(where: { $0.number == id }) {
      ids.append(id)
    }
  }

  func targets(on display: ShotDisplay) -> [WindowSurface] {
    guard Self.valid(display) else { return [] }
    return windows.compactMap { window in
      guard let rect = Self.local(window.bounds, on: display) else { return nil }
      return WindowSurface(number: window.number, pid: window.pid, bounds: rect)
    }
  }

  func matches(
    _ id: CGWindowID, at point: CGPoint, on display: ShotDisplay, current: [WindowSurface]
  ) -> Bool {
    guard Self.valid(display), point.x.isFinite, point.y.isFinite,
      let expected = windows.first(where: { $0.number == id }),
      current.lazy.filter({ $0.number == id }).count == 1
    else { return false }
    // Project every live surface, including small blockers. Test in view coordinates
    // so an exact edge belongs to the same window as in the selection overlay.
    let front = current.first { Self.local($0.bounds, on: display)?.contains(point) == true }
    return front == expected
  }

  private static func local(_ bounds: CGRect, on display: ShotDisplay) -> CGRect? {
    guard valid(bounds) else { return nil }
    let clipped = bounds.intersection(display.quartz)
    guard !clipped.isEmpty else { return nil }
    return CGRect(
      x: clipped.minX - display.quartz.minX, y: display.quartz.maxY - clipped.maxY,
      width: clipped.width, height: clipped.height)
  }

  private static func valid(_ display: ShotDisplay) -> Bool {
    display.id != kCGNullDirectDisplay && display.scale.isFinite && display.scale > 0
      && valid(display.frame) && valid(display.quartz) && display.frame.size == display.quartz.size
  }

  private static func valid(_ rect: CGRect) -> Bool {
    !rect.isNull && !rect.isInfinite && rect.size.width > 0 && rect.size.height > 0
      && rect.minX.isFinite && rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite
      && rect.maxX > rect.minX && rect.maxY > rect.minY
  }
}
