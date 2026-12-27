import Foundation

/// Translate screen-anchored annotations in physical pixels. Never rescale the
/// capture or silently clip an annotation in any undo or redo frame.
struct ShotMigration {
  enum Failure: Error, Equatable {
    case displayChanged, invalidGeometry, outsideSelection, maskChanged
  }

  private struct Canvas {
    let size: CGSize
    let origin: CGPoint
    let content: CGRect

    init(_ area: ShotArea, shadow: Bool) throws {
      let g = area.geometry
      let pad = CGFloat(shadow ? ShotShadow.margin : 0)
      if shadow { _ = try ShotShadow.canvas(width: g.width, height: g.height) }
      size = CGSize(width: CGFloat(g.width) + 2 * pad, height: CGFloat(g.height) + 2 * pad)
      let scale = area.pixelScale
      // ShotGeometry.source is top-left based, unlike ShotArea.rect.
      origin = CGPoint(
        x: (g.source.minX * scale).rounded() - pad,
        y: (g.source.minY * scale).rounded() - pad)
      content = CGRect(origin: .zero, size: size).insetBy(dx: pad, dy: pad)
    }
  }

  private let source: Canvas
  private let target: Canvas
  var sourceSize: CGSize { source.size }
  var targetSize: CGSize { target.size }

  init(from oldArea: ShotArea, to newArea: ShotArea, oldShadow: Bool, newShadow: Bool) throws {
    guard oldArea.display == newArea.display, oldArea.pixelScale == newArea.pixelScale
    else { throw Failure.displayChanged }
    source = try Canvas(oldArea, shadow: oldShadow)
    target = try Canvas(newArea, shadow: newShadow)
  }

  func migrate(_ history: MarkHistory) throws -> MarkHistory {
    if source.origin == target.origin && source.content == target.content { return history }
    guard !history.hasCropHistory else { throw Failure.invalidGeometry }
    return try history.mappingMarks(to: target.size) { mark in try move(mark) }
  }

  private func move(_ mark: Mark) throws -> Mark {
    let dx = source.origin.x - target.origin.x
    let dy = source.origin.y - target.origin.y
    let old = source.size
    let new = target.size
    guard !mark.points.isEmpty, mark.weight.isFinite, mark.weight > 0,
      mark.points.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) })
    else { throw Failure.invalidGeometry }

    var next = mark
    if let clip = mark.contentClip {
      next.contentClip = clip.offsetBy(dx: dx, dy: dy).intersection(target.content)
    }
    next.strokeReference = mark.strokeReference ?? Mark.baseThickness(old)
    next.points = try mark.points.map { point in
      let x = point.x * old.width + dx
      let y = point.y * old.height + dy
      guard x >= 0, y >= 0, x <= new.width, y <= new.height else {
        throw Failure.outsideSelection
      }
      return CGPoint(x: x / new.width, y: y / new.height)
    }

    let bounds = mark.bounds(old)
    let visible: CGRect
    switch mark.ink {
    case .redact, .mosaic:
      visible = mark.coverage(in: old)
      // Normalization can round an integral edge inward by one pixel.
      let redrawn = next.coverage(in: new)
      guard redrawn.contains(visible.offsetBy(dx: dx, dy: dy)) else { throw Failure.maskChanged }
    case .box, .ellipse, .line, .pen, .arrow:
      let pad = mark.thickness(old) / 2
      visible = bounds.insetBy(dx: -pad, dy: -pad)
    case .label, .number, .highlight:
      visible = bounds
    }

    // A retained shadow margin must never substitute for newly excluded image pixels.
    let oldPixels = visible.intersection(source.content)
    let oldDrawing = visible.intersection(CGRect(origin: .zero, size: old))
    guard !oldDrawing.isNull,
      CGRect(origin: .zero, size: new).contains(oldDrawing.offsetBy(dx: dx, dy: dy)),
      oldPixels.isNull || target.content.contains(oldPixels.offsetBy(dx: dx, dy: dy))
    else { throw Failure.outsideSelection }
    return next
  }
}
