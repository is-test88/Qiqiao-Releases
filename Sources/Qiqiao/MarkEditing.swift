import CoreText
import Foundation

struct MarkHistory {
  private(set) var marks: [Mark] = []
  private var past: [[Mark]] = []
  private var future: [[Mark]] = []
  var canUndo: Bool { !past.isEmpty }
  var canRedo: Bool { !future.isEmpty }
  mutating func change(_ edit: (inout [Mark]) -> Void) {
    var next = marks
    edit(&next)
    var number = 0
    for i in next.indices where next[i].ink == .number {
      number += 1
      next[i].caption = String(number)
    }
    guard next != marks else { return }
    past.append(marks)
    if past.count > 100 { past.removeFirst() }
    marks = next
    future = []
  }
  private func covers(_ size: CGSize) -> [(index: Int, rect: CGRect)] {
    let topFirst = marks.indices.reversed()
    let indices = topFirst.filter { marks[$0].ink == .redact }
      + topFirst.filter { marks[$0].ink == .mosaic }
    return indices.map { index in
      (index, marks[index].bounds(size).integral.insetBy(dx: -1, dy: -1))
    }
  }
  func captionCovered(_ mark: Mark, size: CGSize) -> Bool {
    mark.ink == .label && captionCovered(mark, size: size, covers: covers(size))
  }
  private func captionCovered(_ mark: Mark, size: CGSize, covers: [(index: Int, rect: CGRect)])
    -> Bool
  {
    guard mark.ink == .label, !covers.isEmpty else { return false }
    let text = mark.bounds(size)
    return covers.contains { !$0.rect.intersection(text).isEmpty }
  }
  func selection(at point: CGPoint, size: CGSize, tolerance: CGFloat) -> Int? {
    // Match the actual, expanded rectangles painted by Mark.draw. Only a point
    // inside the cover takes priority over nearby visible annotations.
    let covers = covers(size)
    if let cover = covers.first(where: { $0.rect.contains(point) }) { return cover.index }

    let visible = marks.indices.last { index in
      let mark = marks[index]
      guard !mark.ink.isCover, mark.hit(point, size: size, tolerance: tolerance) else {
        return false
      }
      // The inspector reveals the entire caption, even when only part is masked.
      return !captionCovered(mark, size: size, covers: covers)
    }
    return visible
      ?? covers.first {
        marks[$0.index].hit(point, size: size, tolerance: tolerance)
      }?.index
  }

  func mappingMarks(_ transform: (Mark) throws -> Mark) rethrows -> Self {
    var copy = self
    copy.marks = try marks.map(transform)
    copy.past = try past.map { try $0.map(transform) }
    copy.future = try future.map { try $0.map(transform) }
    return copy
  }

  mutating func undo() {
    if let previous = past.popLast() {
      future.append(marks)
      marks = previous
    }
  }
  mutating func redo() {
    if let next = future.popLast() {
      past.append(marks)
      marks = next
    }
  }
}

extension Mark {
  static func baseThickness(_ size: CGSize) -> CGFloat {
    max(2, min(max(size.width, size.height), 2 * min(size.width, size.height)) / 460)
  }
  func thickness(_ size: CGSize) -> CGFloat {
    (strokeReference ?? Self.baseThickness(size)) * weight
  }
  func bounds(_ size: CGSize) -> CGRect {
    let pts = points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
    guard let end = pts.last else { return .null }
    let stroke = thickness(size)
    if ink == .arrow, let first = pts.first {
      return Self.arrowPath(from: first, to: end, line: stroke).boundingBoxOfPath
    }
    if ink == .label || ink == .number {
      let font = CTFontCreateWithName("Helvetica-Bold" as CFString, stroke * 7, nil)
      let line = CTLineCreateWithAttributedString(
        NSAttributedString(
          string: caption,
          attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
      var ascent: CGFloat = 0
      var descent: CGFloat = 0
      let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
      if ink == .label {
        return CGRect(origin: end, size: CGSize(width: width, height: ascent + descent))
      }
      let radius = max(6 * stroke, width / 2 + stroke)
      return CGRect(x: end.x - radius, y: end.y - radius, width: radius * 2, height: radius * 2)
    }
    return pts.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
  }
  func hit(_ point: CGPoint, size: CGSize, tolerance: CGFloat) -> Bool {
    let r = bounds(size)
    let pad = ink == .arrow ? tolerance : tolerance + thickness(size) / 2
    guard r.insetBy(dx: -pad, dy: -pad).contains(point) else { return false }
    let path: CGPath
    switch ink {
    case .line, .arrow, .pen:
      let pts = points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
      guard let first = pts.first, let last = pts.last else { return false }
      if ink == .arrow {
        path = Self.arrowPath(from: first, to: last, line: thickness(size))
        if path.contains(point) { return true }
        if tolerance <= 0 { return false }
      } else {
        let stroke = CGMutablePath()
        stroke.addLines(between: ink == .line ? [first, last] : pts)
        path = stroke
      }
    case .box: path = CGPath(rect: r, transform: nil)
    case .ellipse: path = CGPath(ellipseIn: r, transform: nil)
    default: return true
    }
    return path.copy(strokingWithWidth: 2 * pad, lineCap: .round, lineJoin: .round, miterLimit: 1)
      .contains(point)
  }
  func shifted(_ delta: CGSize, size: CGSize) -> Self {
    let r = bounds(size)
    guard !r.isNull else { return self }
    let dx = min(max(0, size.width - r.maxX), max(min(0, -r.minX), delta.width)) / size.width
    let dy = min(max(0, size.height - r.maxY), max(min(0, -r.minY), delta.height)) / size.height
    var copy = self
    copy.points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
    return copy
  }
}

extension Mark {
  static func unitPoint(_ point: CGPoint, in size: CGSize) -> CGPoint {
    CGPoint(x: min(1, max(0, point.x / size.width)), y: min(1, max(0, point.y / size.height)))
  }

  mutating func extendStroke(to location: CGPoint, in size: CGSize) {
    guard let start = points.first, ink != .label, ink != .number else { return }
    let end = Self.unitPoint(location, in: size)
    if ink != .pen { points = start == end ? [start] : [start, end] }
    else if points.last != end { points.append(end) }
  }
}

extension Mark {
  // Handles are expressed in image pixels. The two canvases have opposite Y axes.
  func handles(in size: CGSize) -> [CGPoint] {
    guard points.count >= 2, let a = points.first, let b = points.last else { return [] }
    let ends = [a, b].map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
    switch ink {
    case .arrow, .line: return ends
    case .box, .ellipse, .highlight, .mosaic, .redact:
      return ends + [CGPoint(x: ends[0].x, y: ends[1].y), CGPoint(x: ends[1].x, y: ends[0].y)]
    default: return []
    }
  }

  func handle(at point: CGPoint, size: CGSize, radius: CGFloat) -> Int? {
    let anchors = handles(in: size)
    func distance(_ i: Int) -> CGFloat { hypot(anchors[i].x - point.x, anchors[i].y - point.y) }
    guard let i = anchors.indices.min(by: { distance($0) < distance($1) }), distance(i) <= radius
    else { return nil }
    return i
  }

  func adjusted(_ delta: CGSize, size: CGSize, handle: Int?) -> Mark {
    let anchors = handles(in: size)
    guard let i = handle, anchors.indices.contains(i) else { return shifted(delta, size: size) }
    let point = Self.unitPoint(CGPoint(x: anchors[i].x + delta.width, y: anchors[i].y + delta.height), in: size)
    var copy = self
    copy.points[i == 0 || i == 2 ? 0 : 1].x = point.x
    copy.points[i == 0 || i == 3 ? 0 : 1].y = point.y
    // Do not collapse a mask to an invisible line.
    if ink == .arrow || ink == .line {
      if copy.points.first == copy.points.last { return self }
    } else if copy.points[0].x == copy.points[1].x || copy.points[0].y == copy.points[1].y { return self }
    return copy
  }

  func drawHandles(_ c: CGContext, size: CGSize, unit: CGFloat) {
    c.saveGState()
    defer { c.restoreGState() }
    c.setLineDash(phase: 0, lengths: [])
    c.setFillColor(gray: 1, alpha: 1)
    c.setStrokeColor(Pigment.blue.color)
    c.setLineWidth(1.5 * unit)
    for point in handles(in: size) {
      let dot = CGRect(origin: point, size: .zero).insetBy(dx: -4 * unit, dy: -4 * unit)
      c.fillEllipse(in: dot)
      c.strokeEllipse(in: dot)
    }
  }
}
