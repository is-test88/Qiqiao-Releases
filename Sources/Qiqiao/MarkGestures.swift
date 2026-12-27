import Foundation

/// Open polylines have their own vertex undo until the entire line is committed.
/// The moving pointer is never inserted into the saved points by a redraw.
struct PolylineDraft {
  private(set) var mark: Mark?
  var active: Bool { mark != nil }

  mutating func add(_ vertex: Mark) {
    guard vertex.ink == .line, let point = vertex.points.first else { return }
    if mark == nil {
      mark = vertex
      mark?.points = [point]
    } else if mark?.points.last != point {
      mark?.points.append(point)
    }
  }

  func preview(to unit: CGPoint, size: CGSize, constrained: Bool = false) -> Mark? {
    guard var line = mark, let last = line.points.last else { return nil }
    let location = CGPoint(x: unit.x * size.width, y: unit.y * size.height)
    let end = line.endpoint(from: last, to: location, in: size, constrained: constrained)
    if last != end { line.points.append(end) }
    return line
  }

  mutating func undoVertex() {
    guard active else { return }
    mark?.points.removeLast()
    if mark?.points.isEmpty == true { cancel() }
  }

  mutating func updateStyle(_ edit: (inout MarkStyle) -> Void) {
    guard var line = mark else { return }
    edit(&line.style)
    mark = line
  }

  mutating func finish() -> Mark? {
    defer { cancel() }
    guard let mark, mark.points.count >= 2 else { return nil }
    return mark
  }

  mutating func cancel() { mark = nil }
}

/// The key points to the edge being changed. Shift reverses its motion.
/// Each step is one physical pixel even on Retina and zoomed canvases.
enum CropEdge: UInt16 {
  case left = 123, right = 124, down = 125, up = 126

  func adjusted(_ rect: CGRect, within bounds: CGRect, shrinking: Bool) -> CGRect {
    guard bounds.contains(rect), rect.width >= 1, rect.height >= 1 else { return rect }
    let d: CGFloat = shrinking ? -1 : 1
    var left = rect.minX, right = rect.maxX, top = rect.minY, bottom = rect.maxY
    switch self {
    case .left: left = min(right - 1, max(bounds.minX, left - d))
    case .right: right = max(left + 1, min(bounds.maxX, right + d))
    case .up: top = min(bottom - 1, max(bounds.minY, top - d))
    case .down: bottom = max(top + 1, min(bounds.maxY, bottom + d))
    }
    return CGRect(x: left, y: top, width: right - left, height: bottom - top)
  }
}
