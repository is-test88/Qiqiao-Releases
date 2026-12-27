import AppKit
import QuartzCore

/// The opening screenshot never changes while dragging. Keep it as the layer's
/// source, with independent rectangles for the shade and the selection border.
/// Text uses small local bitmaps. Shapes and borders stay as vectors.
@MainActor final class RegionFrozenOverlay {
  private let backdrop = CALayer()
  private let picker = CALayer()
  private let selected = CALayer(), selectedImage = CALayer()
  private let annotations = CALayer()
  private let shade = (0..<4).map { _ in CALayer() }
  private let inner = CALayer(), outer = CALayer(), highlight = CALayer()
  private let dots = (0..<8).map { _ in CALayer() }
  private let labels = (0..<2).map { _ in CALayer() }
  private var nextLabel = 0

  init() {
    backdrop.magnificationFilter = .nearest
    backdrop.minificationFilter = .nearest
    // A fully transparent hole in a borderless panel passes clicks through.
    // This is behind the snapshot and has no effect on opaque pixels.
    backdrop.backgroundColor = NSColor.black.withAlphaComponent(1 / 255).cgColor
    for layer in shade { layer.backgroundColor = NSColor.black.withAlphaComponent(0.23).cgColor }
    inner.borderColor = NSColor.black.cgColor
    outer.borderColor = NSColor.white.cgColor
    highlight.borderWidth = 2
    for dot in dots {
      dot.backgroundColor = NSColor.white.cgColor
      dot.borderColor = NSColor.darkGray.cgColor
      dot.borderWidth = 1
      dot.cornerRadius = 4.5
    }
    selected.masksToBounds = true
    selectedImage.magnificationFilter = .nearest
    selectedImage.minificationFilter = .nearest
    selected.addSublayer(selectedImage)
    annotations.anchorPoint = .zero
    annotations.masksToBounds = true
    backdrop.sublayers = [selected, annotations] + shade + [inner, outer, highlight] + dots + labels
  }

  func detach() {
    picker.removeFromSuperlayer()
    picker.sublayers = nil
    backdrop.removeFromSuperlayer()
    backdrop.contents = nil
    selectedImage.contents = nil
    selectedImage.sublayers = nil
    annotations.sublayers = nil
  }

  func pickWindows(in host: CALayer, frames: [CGRect], hover: CGRect?) {
    if backdrop.superlayer != nil { detach() }
    host.contents = nil
    if picker.superlayer !== host { host.insertSublayer(picker, at: 0) }
    picker.frame = host.bounds
    picker.sublayers = nil
    // The nonzero fill combines overlaps before subtraction. An even-odd
    // path alone would shade the intersection of two selected windows.
    let targets = CGMutablePath()
    for frame in frames { targets.addRect(frame) }
    let outside = CAShapeLayer()
    outside.frame = host.bounds
    let canvas = CGPath(rect: host.bounds, transform: nil)
    outside.path = frames.isEmpty ? canvas : canvas.subtracting(targets, using: .winding)
    outside.fillColor = NSColor.black.withAlphaComponent(0.23).cgColor
    picker.addSublayer(outside)
    if !frames.isEmpty {
      let borders = CAShapeLayer()
      borders.frame = host.bounds
      borders.fillColor = nil
      borders.path = targets
      borders.strokeColor = NSColor.systemOrange.cgColor
      borders.lineWidth = 3
      picker.addSublayer(borders)
    }
    if let hover, !hover.isEmpty {
      let focus = CAShapeLayer()
      focus.frame = host.bounds
      focus.fillColor = nil
      focus.path = CGPath(rect: hover, transform: nil)
      focus.strokeColor = NSColor.white.cgColor
      focus.lineWidth = 1.5
      focus.lineDashPattern = [5, 4]
      picker.addSublayer(focus)
    }
  }

  private func showWindow(_ still: SelectionStill?) {
    guard let still, !still.segments.isEmpty else {
      selectedImage.sublayers = nil
      selectedImage.contents = still?.image
      return
    }
    // Giving Core Animation the joined provider forces every row to decode.
    // Place the original captures on the very same pixel edges as the export.
    selectedImage.contents = nil
    if selectedImage.sublayers?.count != still.segments.count {
      selectedImage.sublayers = still.segments.map { _ in CALayer() }
    }
    let fit = CGAffineTransform(scaleX: selectedImage.bounds.width / CGFloat(still.image.width),
                                y: selectedImage.bounds.height / CGFloat(still.image.height))
    for (layer, segment) in zip(selectedImage.sublayers ?? [], still.segments) {
      layer.frame = segment.destination.applying(fit)
      layer.contents = segment.image
    }
  }

  func present(opening: CGImage?, still: SelectionStill?, on display: ShotDisplay?, selection: CGRect,
               preview: RegionMarkPreview, scale: CGFloat) {
    // Leave SCK's image in its original profile and native storage. A snapped
    // window may extend past the selection because of its shadow or a crop.
    backdrop.contents = opening
    if let display, let still, still.image !== opening, !selection.isEmpty {
      selected.frame = selection
      selectedImage.frame = still.frame(on: display).offsetBy(dx: -selection.minX, dy: -selection.minY)
      showWindow(still)
    } else {
      showWindow(nil)
    }
    preview.present(in: annotations, rect: selection, scale: scale)
  }

  func update(in host: CALayer, rect: CGRect, hover: CGRect?, handles: Bool, outline: Bool) {
    // Keep the restored opening frame below AppKit's toolbar.
    if picker.superlayer != nil { detach() }
    host.contents = nil
    if backdrop.superlayer !== host { host.insertSublayer(backdrop, at: 0) }
    let bounds = host.bounds
    backdrop.frame = bounds
    let pixel = 1 / max(host.contentsScale, 1)
    let bright = (rect.isEmpty ? (hover ?? .zero) : rect).intersection(bounds)
    if bright.isEmpty {
      shade[0].frame = bounds
      for layer in shade.dropFirst() { layer.frame = .zero }
    } else {
      shade[0].frame = CGRect(x: 0, y: 0, width: bounds.width, height: bright.minY)
      shade[1].frame = CGRect(x: 0, y: bright.maxY, width: bounds.width, height: bounds.maxY - bright.maxY)
      shade[2].frame = CGRect(x: 0, y: bright.minY, width: bright.minX, height: bright.height)
      shade[3].frame = CGRect(x: bright.maxX, y: bright.minY, width: bounds.maxX - bright.maxX, height: bright.height)
    }
    inner.borderWidth = pixel
    outer.borderWidth = pixel
    inner.frame = rect.isEmpty ? .zero : rect.insetBy(dx: -pixel, dy: -pixel)
    outer.frame = rect.isEmpty ? .zero : rect.insetBy(dx: -2 * pixel, dy: -2 * pixel)
    highlight.frame = outline ? hover ?? .zero : .zero
    highlight.borderColor = NSColor.systemOrange.cgColor
    for dot in dots { dot.isHidden = !handles }
    if handles {
      for (dot, handle) in zip(dots, RegionGrid.handles(rect)) {
        dot.frame = handle.hit.insetBy(dx: 1.5, dy: 1.5)
      }
    }
    for label in labels { label.isHidden = true }
    nextLabel = 0
  }

  func badge(_ box: CGRect, render: (CGRect) -> Void) {
    let scale = max((picker.superlayer ?? backdrop.superlayer)?.contentsScale ?? 1, 1)
    guard picker.superlayer != nil || labels.indices.contains(nextLabel),
      let context = CGContext(data: nil, width: Int(ceil(box.width * scale)), height: Int(ceil(box.height * scale)),
        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return }
    let label: CALayer
    if picker.superlayer != nil {
      label = CALayer()
      picker.addSublayer(label)
    } else {
      label = labels[nextLabel]
      nextLabel += 1
    }
    context.scaleBy(x: scale, y: scale)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    render(CGRect(origin: .zero, size: box.size))
    NSGraphicsContext.restoreGraphicsState()
    label.frame = CGRect(x: (box.minX * scale).rounded() / scale, y: (box.minY * scale).rounded() / scale,
      width: box.width, height: box.height)
    label.contentsScale = scale
    label.contents = context.makeImage()
    label.isHidden = false
  }
}

/// A single preview calculation feeds both off-screen drawing and screen layers.
/// All mark positions, widths, coverage and crop clips use image pixels.
@MainActor struct RegionMarkPreview {
  let marks: [Mark]
  let source: CGImage?
  let focus: Mark?
  let draft: Mark?

  func present(in canvas: CALayer, rect: CGRect, scale: CGFloat) {
    guard !rect.isEmpty, !marks.isEmpty || draft != nil else { canvas.sublayers = nil; return }
    let size = CGSize(width: rect.width * scale, height: rect.height * scale)
    // The same upper-left origin and Y direction as Mark.drawAnnotations.
    canvas.bounds = CGRect(origin: .zero, size: size)
    canvas.position = CGPoint(x: rect.minX, y: rect.maxY)
    canvas.setAffineTransform(CGAffineTransform(scaleX: 1 / scale, y: -1 / scale))

    // Preserve Flatten's four passes. Numbers stay above normal ink. Both
    // kinds of opaque cover are above every annotation, including numbers.
    var layers: [CALayer] = []
    for mark in marks where !mark.ink.isCover && mark.ink != .number {
      if let drawing = shape(mark, size: size) { layers.append(drawing) }
    }
    for mark in marks where mark.ink == .number {
      if let drawing = text(mark, size: size) { layers.append(drawing) }
    }
    let covers = marks.compactMap { $0.ink.isCover ? $0.coverage(in: size) : nil }
    for mark in marks where mark.ink == .mosaic {
      let box = mark.coverage(in: size)
      guard !box.isEmpty else { continue }
      let base = ImageTools.mosaicBackground(around: box, in: source, canvas: size, excluding: covers)
      // The texture is a fully opaque, low-resolution grid of public colors.
      // Never magnify or alpha-blend the hidden pixels to generate it.
      let cover = CALayer()
      cover.frame = box
      cover.backgroundColor = base.color
      cover.masksToBounds = true
      if let grid = ImageTools.safeMosaicGrid(covering: box, canvas: size, background: base) {
        let texture = CALayer()
        texture.frame = grid.rect.offsetBy(dx: -box.minX, dy: -box.minY)
        texture.contents = grid.image
        texture.magnificationFilter = .nearest
        texture.minificationFilter = .nearest
        cover.addSublayer(texture)
      }
      layers.append(cover)
    }
    for mark in marks where mark.ink == .redact {
      let box = mark.coverage(in: size)
      guard !box.isEmpty else { continue }
      let cover = CALayer()
      cover.frame = box
      cover.backgroundColor = mark.pigment.color
      layers.append(cover)
    }
    if let focus { layers += handles(focus, size: size, scale: scale) }
    if let draft {
      if draft.points.count > 1 { layers += handles(draft, size: size, scale: scale) }
      else if let p = draft.points.first {
        let dot = CALayer()
        dot.frame = CGRect(x: p.x * size.width, y: p.y * size.height, width: 0, height: 0)
          .insetBy(dx: -3 * scale, dy: -3 * scale)
        dot.cornerRadius = 3 * scale
        dot.backgroundColor = draft.pigment.color
        layers.append(dot)
      }
    }
    canvas.sublayers = layers
  }

  private func handles(_ mark: Mark, size: CGSize, scale: CGFloat) -> [CALayer] {
    mark.handles(in: size).compactMap { point in
      if mark.contentClip != nil, mark.handle(at: point, size: size, radius: 1) == nil { return nil }
      let dot = CALayer()
      dot.frame = CGRect(origin: point, size: .zero).insetBy(dx: -4.75 * scale, dy: -4.75 * scale)
      dot.cornerRadius = 4.75 * scale
      dot.backgroundColor = CGColor(gray: 1, alpha: 1)
      dot.borderColor = Pigment.blue.color
      dot.borderWidth = 1.5 * scale
      return dot
    }
  }

  // Core Text still uses the exact export drawing code. Limit its backing to
  // the glyphs and an em of overhang rather than the whole captured display.
  private func text(_ mark: Mark, size: CGSize) -> CALayer? {
    let pad = 8 * mark.thickness(size)
    let box = mark.bounds(size).insetBy(dx: -pad, dy: -pad).integral
      .intersection(CGRect(origin: .zero, size: size))
    guard !box.isEmpty, let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(data: nil, width: Int(box.width), height: Int(box.height), bitsPerComponent: 8,
        bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
    else { return nil }
    context.translateBy(x: -box.minX, y: -box.minY)
    Mark.drawAnnotations([mark], in: context, size: size)
    let layer = CALayer()
    layer.frame = box
    layer.contents = context.makeImage()
    return layer
  }

  private func shape(_ mark: Mark, size: CGSize) -> CALayer? {
    guard let first = mark.points.first, let last = mark.points.last else { return nil }
    func point(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * size.width, y: p.y * size.height) }
    let stroke = mark.thickness(size)
    let color = mark.pigment.color.copy(alpha: CGFloat(mark.style.percent) / 100)
    let shape = CAShapeLayer()
    shape.frame = CGRect(origin: .zero, size: size)
    shape.fillColor = nil
    shape.lineCap = .round
    shape.lineJoin = .round
    shape.lineWidth = stroke
    switch mark.ink {
    case .label, .number: return text(mark, size: size)
    case .mosaic, .redact: return nil
    case .line, .pen:
      let path = CGMutablePath()
      path.addLines(between: mark.points.map(point))
      shape.path = path
      shape.strokeColor = color
    case .box:
      shape.path = CGPath(rect: mark.bounds(size), transform: nil)
      shape.strokeColor = color
    case .ellipse:
      shape.path = CGPath(ellipseIn: mark.bounds(size), transform: nil)
      shape.strokeColor = color
    case .arrow:
      shape.path = Mark.arrowPath(from: point(first), to: point(last), line: stroke)
      shape.fillColor = color
    case .highlight:
      shape.path = CGPath(rect: mark.bounds(size), transform: nil)
      shape.fillColor = color
    }
    guard let clip = mark.contentClip else { return shape }
    guard !clip.isEmpty else { return nil }
    let clipped = CALayer()
    clipped.frame = clip
    clipped.bounds = clip
    clipped.masksToBounds = true
    clipped.addSublayer(shape)
    return clipped
  }
}
