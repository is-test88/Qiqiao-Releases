import CoreText
import Foundation

struct MarkHistory: Equatable {
  // A crop and its translated annotations must always travel through history together.
  private struct Frame: Equatable {
    var marks: [Mark] = []
    var crop: CGRect?

    // Two normalization paths can differ by a few ulps after cropping.
    // Collapse only this noise, never a real edit, crop or style change.
    func equivalent(to other: Self, canvas: CGSize) -> Bool {
      guard crop == other.crop, marks.count == other.marks.count else { return false }
      let size = crop?.size ?? canvas
      return zip(marks, other.marks).allSatisfy { lhs, rhs in
        if lhs == rhs { return true }
        var comparable = lhs
        comparable.points = rhs.points
        guard comparable == rhs, lhs.points.count == rhs.points.count else { return false }
        return zip(lhs.points, rhs.points).allSatisfy {
          abs($0.x - $1.x) * size.width <= 1e-7 && abs($0.y - $1.y) * size.height <= 1e-7
        }
      }
    }
  }
  private var current = Frame()
  private var past: [Frame] = []
  private var future: [Frame] = []
  private var originalCrop: CGRect?
  var marks: [Mark] { current.marks }
  var crop: CGRect? { current.crop }
  var frameRect: CGRect? { crop ?? originalCrop }
  var hasCropHistory: Bool {
    crop != nil || past.contains { $0.crop != nil } || future.contains { $0.crop != nil }
  }
  var canUndo: Bool { !past.isEmpty }
  var canRedo: Bool { !future.isEmpty }
  var hasInkHistory: Bool {
    !marks.isEmpty || past.contains { !$0.marks.isEmpty } || future.contains { !$0.marks.isEmpty }
  }

  init(marks: [Mark] = []) { current.marks = marks }

  /// Transfer real edit operations, never the rest of the frozen screen.
  /// A former crop is replayable only inside the pixels the user handed off.
  /// Coalesce steps that would only expose unselected desktop content.
  func forEditor(content size: CGSize, padding: CGFloat) -> Self {
    let content = frameRect ?? CGRect(origin: .zero, size: size)
    let canvas = content.insetBy(dx: -padding, dy: -padding)
    let bounds = CGRect(origin: .zero, size: canvas.size)
    let constrain = padding > 0 || hasCropHistory
    func translate(_ frame: Frame) -> Frame {
      let from = frame.crop ?? originalCrop ?? content
      let retainCrop = from != content && content.contains(from)
      let to = retainCrop ? from : canvas
      let crop = retainCrop ? from.offsetBy(dx: -canvas.minX, dy: -canvas.minY) : nil
      let translated = frame.marks.map { mark in
        var result = mark.reframed(from: from, to: to)
        if constrain {
          let approved = content.offsetBy(dx: -to.minX, dy: -to.minY)
          result.contentClip = result.contentClip?.intersection(approved) ?? approved
        }
        return result
      }
      return Frame(marks: translated, crop: crop)
    }
    var result = Self()
    result.current = translate(current)
    result.originalCrop = bounds
    func replayable(_ frames: [Frame]) -> [Frame] {
      var previous = result.current
      var kept: [Frame] = []
      for frame in frames.reversed() {
        let next = translate(frame)
        if !previous.equivalent(to: next, canvas: bounds.size) {
          kept.append(next)
          previous = next
        }
      }
      return kept.reversed()
    }
    result.past = replayable(past)
    result.future = replayable(future)
    return result
  }

  private mutating func commit(_ frame: Frame) {
    past.append(current)
    if past.count > 100 { past.removeFirst() }
    current = frame
    future = []
  }

  // The rectangles are physical pixels in the same top-left coordinate system.
  // Never clamp points to the new crop: expanding must recover even fully hidden strokes.
  mutating func reframe(from source: CGRect, to target: CGRect) {
    guard !source.isEmpty, !target.isEmpty, source != target else { return }
    if originalCrop == nil { originalCrop = source }
    commit(Frame(marks: marks.map { $0.reframed(from: source, to: target) },
                 crop: target == originalCrop ? nil : target))
  }

  mutating func change(_ edit: (inout [Mark]) -> Void) {
    var next = marks
    edit(&next)
    var number = 0
    for i in next.indices where next[i].ink == .number {
      number += 1
      next[i].caption = String(number)
    }
    guard next != marks else { return }
    commit(Frame(marks: next, crop: crop))
  }
  private func covers(_ size: CGSize) -> [(index: Int, rect: CGRect)] {
    let topFirst = marks.indices.reversed()
    let indices = topFirst.filter { marks[$0].ink == .redact }
      + topFirst.filter { marks[$0].ink == .mosaic }
    return indices.map { index in
      (index, marks[index].coverage(in: size))
    }
  }
  func captionCovered(_ mark: Mark, size: CGSize) -> Bool {
    mark.ink == .label && captionCovered(mark, size: size, covers: covers(size))
  }
  private func captionCovered(_ mark: Mark, size: CGSize, covers: [(index: Int, rect: CGRect)])
    -> Bool
  {
    guard mark.ink == .label else { return false }
    let text = mark.bounds(size)
    // A partially clipped caption must not reveal its full text in the inspector.
    if let clip = mark.contentClip, !clip.contains(text) { return true }
    return covers.contains { !$0.rect.intersection(text).isEmpty }
  }
  func selection(at point: CGPoint, size: CGSize, tolerance: CGFloat) -> Int? {
    // Match the actual, expanded rectangles painted by Mark.draw. Only a point
    // inside the cover takes priority over nearby visible annotations.
    let covers = covers(size)
    if let cover = covers.first(where: { $0.rect.contains(point) }) { return cover.index }

    // Badge hit testing follows the same z-order as the compositor.
    if let badge = marks.indices.last(where: {
      marks[$0].ink == .number && marks[$0].hit(point, size: size, tolerance: tolerance)
    }) { return badge }
    let visible = marks.indices.last { index in
      let mark = marks[index]
      guard !mark.ink.isCover, mark.ink != .number, mark.hit(point, size: size, tolerance: tolerance) else {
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

  func mappingMarks(to canvas: CGSize, _ transform: (Mark) throws -> Mark) rethrows -> Self {
    var copy = self
    copy.originalCrop = CGRect(origin: .zero, size: canvas)
    copy.current.marks = try marks.map(transform)
    copy.past = try past.map { Frame(marks: try $0.marks.map(transform), crop: $0.crop) }
    copy.future = try future.map { Frame(marks: try $0.marks.map(transform), crop: $0.crop) }
    return copy
  }

  mutating func undo() {
    if let previous = past.popLast() {
      future.append(current)
      current = previous
    }
  }
  mutating func redo() {
    if let next = future.popLast() {
      past.append(current)
      current = next
    }
  }
}

extension Mark {
  func reframed(from source: CGRect, to target: CGRect) -> Self {
    guard source != target, !source.isEmpty, !target.isEmpty else { return self }
    let dx = source.minX - target.minX
    let dy = source.minY - target.minY
    var copy = self
    copy.contentClip = contentClip?.offsetBy(dx: dx, dy: dy)
    copy.strokeReference = strokeReference ?? Self.baseThickness(source.size)
    copy.points = points.map {
      CGPoint(x: ($0.x * source.width + dx) / target.width,
              y: ($0.y * source.height + dy) / target.height)
    }
    return copy
  }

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
    if let clip = contentClip, !clip.contains(point) { return false }
    let r = bounds(size)
    if let clip = contentClip, !clip.intersects(r.insetBy(dx: -thickness(size) / 2, dy: -thickness(size) / 2)) {
      return false
    }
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
        stroke.addLines(between: pts)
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
    let canvas = CGRect(origin: .zero, size: size)
    let clip = contentClip?.intersection(canvas) ?? canvas
    guard !r.isNull, !clip.isEmpty else { return self }
    let dx = min(max(0, clip.maxX - r.maxX), max(min(0, clip.minX - r.minX), delta.width)) / size.width
    let dy = min(max(0, clip.maxY - r.maxY), max(min(0, clip.minY - r.minY), delta.height)) / size.height
    var copy = self
    copy.points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
    return copy
  }
}

extension Mark {
  static func unitPoint(_ point: CGPoint, in size: CGSize) -> CGPoint {
    CGPoint(x: min(1, max(0, point.x / size.width)), y: min(1, max(0, point.y / size.height)))
  }

  mutating func extendStroke(to location: CGPoint, in size: CGSize, constrained: Bool = false) {
    guard let start = points.first, ink != .label, ink != .number else { return }
    let end = endpoint(from: start, to: location, in: size, constrained: constrained)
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
    case .arrow: return ends
    case .line: return points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
    case .box, .ellipse, .highlight, .mosaic, .redact:
      return ends + [CGPoint(x: ends[0].x, y: ends[1].y), CGPoint(x: ends[1].x, y: ends[0].y)]
    default: return []
    }
  }

  func handle(at point: CGPoint, size: CGSize, radius: CGFloat) -> Int? {
    guard allowsHandle(point) else { return nil }
    let anchors = handles(in: size)
    func distance(_ i: Int) -> CGFloat { hypot(anchors[i].x - point.x, anchors[i].y - point.y) }
    let visible = anchors.indices.filter { allowsHandle(anchors[$0]) }
    guard let i = visible.min(by: { distance($0) < distance($1) }), distance(i) <= radius
    else { return nil }
    return i
  }

  private func allowsHandle(_ point: CGPoint) -> Bool {
    guard let clip = contentClip else { return true }
    return !clip.isEmpty && clip.insetBy(dx: -1e-7, dy: -1e-7).contains(point)
  }

  func adjusted(_ delta: CGSize, size: CGSize, handle: Int?, constrained: Bool = false) -> Mark {
    let anchors = handles(in: size)
    guard let i = handle, anchors.indices.contains(i) else {
      let move = constrained ? delta.axisLocked : delta
      return shifted(move, size: size)
    }
    guard allowsHandle(anchors[i]) else { return self }
    var location = CGPoint(x: anchors[i].x + delta.width, y: anchors[i].y + delta.height)
    if let clip = contentClip {
      location.x = min(clip.maxX, max(clip.minX, location.x))
      location.y = min(clip.maxY, max(clip.minY, location.y))
    }
    var copy = self
    if ink == .line || ink == .arrow {
      let previous = i == 0 ? 1 : i - 1
      let point = endpoint(from: points[previous], to: location, in: size, constrained: constrained)
      guard point != points[previous], i + 1 >= points.count || point != points[i + 1] else { return self }
      copy.points[i] = point
      return copy
    }
    let anchor = anchors[i ^ 1]
    let opposite = CGPoint(x: anchor.x / size.width, y: anchor.y / size.height)
    let point = endpoint(from: opposite, to: location, in: size, constrained: constrained)
    copy.points[i == 0 || i == 2 ? 0 : 1].x = point.x
    copy.points[i == 0 || i == 3 ? 0 : 1].y = point.y
    // Do not collapse a mask to an invisible line.
    if copy.points[0].x == copy.points[1].x || copy.points[0].y == copy.points[1].y { return self }
    return copy
  }

  func drawHandles(_ c: CGContext, size: CGSize, unit: CGFloat) {
    c.saveGState()
    defer { c.restoreGState() }
    c.setLineDash(phase: 0, lengths: [])
    c.setFillColor(gray: 1, alpha: 1)
    c.setStrokeColor(Pigment.blue.color)
    c.setLineWidth(1.5 * unit)
    for point in handles(in: size) where allowsHandle(point) {
      let dot = CGRect(origin: point, size: .zero).insetBy(dx: -4 * unit, dy: -4 * unit)
      c.fillEllipse(in: dot)
      c.strokeEllipse(in: dot)
    }
  }
}

// Both the editor and the screen overlay measure distances in image pixels.
// Locking in normalized space would make a square a rectangle on a wide canvas.
extension CGSize {
  var axisLocked: CGSize {
    abs(width) >= abs(height) ? CGSize(width: width, height: 0) : CGSize(width: 0, height: height)
  }
}

extension Mark {
  func endpoint(from start: CGPoint, to location: CGPoint, in size: CGSize, constrained: Bool) -> CGPoint {
    let free = Self.unitPoint(location, in: size)
    guard constrained else { return free }
    let origin = CGPoint(x: start.x * size.width, y: start.y * size.height)
    let dx = location.x - origin.x
    let dy = location.y - origin.y
    switch ink {
    case .line, .arrow:
      return abs(dx) >= abs(dy) ? CGPoint(x: free.x, y: start.y) : CGPoint(x: start.x, y: free.y)
    case .box, .ellipse:
      let left = dx < 0 || (dx == 0 && origin.x > size.width / 2)
      let up = dy < 0 || (dy == 0 && origin.y > size.height / 2)
      let spaceX = left ? origin.x : size.width - origin.x
      let spaceY = up ? origin.y : size.height - origin.y
      let side = max(0, min(max(abs(dx), abs(dy)), spaceX, spaceY))
      return CGPoint(x: (origin.x + (left ? -side : side)) / size.width,
                     y: (origin.y + (up ? -side : side)) / size.height)
    default: return free
    }
  }
}
