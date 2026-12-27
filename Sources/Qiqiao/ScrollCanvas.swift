import CoreGraphics
import Foundation

// Document coordinates are relative to the first viewport. Moving through the
// interior updates the tracking frame but never inserts another copy of a row.
struct ScrollCanvas: Sendable {
  private final class Frame: Sendable {
    let image: ScrollArchive
    let lines: ScanLines
    let y: Int
    let movingColumns: UInt64
    init(image: ScrollArchive, lines: ScanLines, y: Int, movingColumns: UInt64 = 0) {
      self.image = image
      self.lines = lines
      self.y = y
      self.movingColumns = movingColumns
    }
    func distance(from previous: CGImage, to next: CGImage, lines other: ScanLines) throws -> Int {
      func match(_ a: ScanLines, _ b: ScanLines, _ left: CGImage, _ right: CGImage) throws -> Int? {
        do { return try a.streamedDisplacement(to: b) }
        catch StitchError.ambiguous {
          do { return try a.bridge(to: b, previous: left, next: right) }
          catch StitchError.ambiguous { return nil }
        }
      }
      if lines.pixels == other.pixels { return 0 }
      if let offset = try lines.trackedOffset(to: other, allowStationaryRepaint: true) { return offset }
      if let offset = try lines.featureOffset(to: other) { return offset }
      let down = try match(lines, other, previous, next)
      let up = try match(other, lines, next, previous)
      switch (down, up) {
      case (let d?, nil): return d
      case (nil, let d?): return -d
      case (0, 0): return 0
      case (nil, nil):
        if let offset = try lines.distinctRowOffset(to: other) { return offset }
        throw StitchError.ambiguous
      default: throw StitchError.ambiguous
      }
    }
  }

  private struct Change: Sendable {
    let atTop: Bool
    let previous: Frame
    // Keep the original identity only while the very first step is undoable.
    // An untouched edge must not pin the whole initial viewport indefinitely.
    let initial: CGImage?
  }
  // Sparse grayscale checkpoints outlive the full-resolution undo cache.
  // A quick rewind rarely lands on an identical viewport. Use sampled
  // landmarks to shortlist candidates before checking their full overlap.
  private struct Anchor: Sendable {
    private static let minimumVotes = 4
    let y: Int
    let lines: ScanLines?
    let samples: [(Int, UInt64)]
    init(_ frame: Frame) {
      y = frame.y
      let rows = frame.lines.landmarks().compactMap { $0.value >= 0 ? ($0.value, $0.key) : nil }
        .sorted { $0.0 < $1.0 }
      samples = stride(from: 0, to: rows.count, by: max(1, rows.count / 48)).map { rows[$0] }
      // Retain the spacing of checkpoints, but skip grayscale storage for
      // those that cannot receive enough distinct votes to be checked.
      lines = samples.count >= Self.minimumVotes ? frame.lines : nil
    }

    func agrees(with keys: [UInt64: Int]) -> Bool {
      var votes = [Int: Int]()
      for (y, key) in samples {
        guard let z = keys[key], z >= 0 else { continue }
        votes[y - z, default: 0] += 1
        if votes[y - z] == Self.minimumVotes { return true }
      }
      return false
    }
  }
  private var anchors: [Anchor] = []
  private var history: [Change] = []
  private var upper: [ScrollArchive] = []
  private var lower: [ScrollArchive] = []
  private var top: Frame?
  private var bottom: Frame?
  private var current: Frame?
  // A hovered card may be delivered unchanged for the rest of a pause.
  // Remember one verified variant of the current viewport, never a full bitmap.
  private(set) var stationaryPixels: [UInt8]?
  private let pixelBudget: Int
  init(pixelBudget: Int = min(160_000_000, Int(ProcessInfo.processInfo.physicalMemory / 160))) {
    self.pixelBudget = pixelBudget
  }
  // Preserve image identity for direct captures. Queued frames keep an
  // immutable provider, so a second viewport need not stay decoded.
  private(set) var last: CGImage?
  var count: Int { current == nil ? 0 : upper.count + lower.count + 1 }
  var canUndo: Bool { !history.isEmpty }
  var height: Int {
    guard let top, let bottom else { return 0 }
    return bottom.y - top.y + top.image.height
  }
  var position: Int { (current?.y ?? 0) - (top?.y ?? 0) }
  var limitHint: String { "已达图像容量上限，可复制或撤回" }

  @concurrent func adding(_ image: CGImage) async throws -> Self {
    var canvas = self
    _ = try canvas.append(image)
    return canvas
  }

  @concurrent func adding(_ queued: ScrollArchive) async throws -> Self {
    var canvas = self
    try Task.checkCancellation()
    _ = try canvas.append(queued.image(), archive: queued)
    return canvas
  }

  @discardableResult mutating func append(_ image: CGImage) throws -> Bool {
    try append(image, archive: nil)
  }

  private mutating func append(_ image: CGImage, archive: ScrollArchive?) throws -> Bool {
    try Task.checkCancellation()
    guard image.height <= pixelBudget / image.width else { throw StitchError.limit }
    let lines = try ScanLines(image)
    guard let current, let last, let top, let bottom else {
      let source = try archive?.cropSource() ?? image
      let first = Frame(image: archive ?? ScrollArchive(image), lines: lines, y: 0)
      anchors = [Anchor(first)]
      self.current = first
      self.last = source
      self.top = first
      self.bottom = first
      return true
    }
    guard image.width == current.image.width, image.height == current.image.height
    else { throw StitchError.changedSize }
    if let stationaryPixels, stationaryPixels == lines.pixels { return false }
    let distance: Int
    do {
      distance = try current.distance(from: last, to: image, lines: lines)
    } catch StitchError.ambiguous {
      let known = [top, bottom] + history.map(\.previous)
      var positions = Set(known.filter { $0.lines.pixels == lines.pixels }.map(\.y))
      let keys = lines.landmarks()
      func check(_ reference: ScanLines, at y: Int) throws {
        guard y != current.y, let offset = try reference.trackedOffset(to: lines) else { return }
        let location = y + offset
        // Only an overlapping edge can extend the document. Never fill a missing screen.
        guard (location >= top.y || y == top.y) && (location <= bottom.y || y == bottom.y)
        else { return }
        positions.insert(location)
      }
      try check(top.lines, at: top.y)
      if top.y != bottom.y { try check(bottom.lines, at: bottom.y) }
      for anchor in anchors where anchor.y > top.y && anchor.y < bottom.y {
        if let reference = anchor.lines, anchor.agrees(with: keys) {
          try check(reference, at: anchor.y)
        }
        if positions.count > 1 { throw StitchError.ambiguous }
      }
      guard positions.count == 1, let y = positions.first else { throw StitchError.ambiguous }
      distance = y - current.y
    }
    if distance == 0 {
      if lines.pixels != current.lines.pixels { stationaryPixels = lines.pixels }
      return false
    }
    let location = current.y + distance
    let atTop = location < top.y
    let outside = atTop || location > bottom.y
    let edge = atTop ? top : bottom
    let delta = abs(location - edge.y)
    guard !outside || height + delta <= pixelBudget / image.width else { throw StitchError.limit }
    let moving = try current.lines.movingColumns(to: lines, by: distance, previously: current.movingColumns)
    let source = try archive?.cropSource() ?? image
    let next = Frame(image: archive ?? ScrollArchive(image, compress: outside), lines: lines,
      y: location, movingColumns: moving)
    if outside {
      // Connect viewport midpoints at the middle of their overlap. Each strip
      // owns its pixels: CGImage.cropping alone would retain the full surface.
      let previous = try edge === current ? last : edge.image.cropSource()
      let strip = try ScrollArchive(Self.ribbon(atTop ? image : previous, atTop ? previous : image, delta))
      try Task.checkCancellation()
      if atTop {
        upper.append(strip)
        self.top = next
      } else {
        lower.append(strip)
        self.bottom = next
      }
      if !anchors.contains(where: { abs($0.y - next.y) < image.height / 2 }) {
        anchors.append(Anchor(next))
        if anchors.count > min(256, 12_000_000 / (image.height * ScanLines.columns)) {
          anchors.removeFirst()
        }
      }
      history.append(Change(atTop: atTop, previous: edge, initial: top === bottom ? last : nil))
      // Preserve the existing undo depth, even for incompressible frames.
      let depth = max(1, min(16, 12_000_000 / image.width / image.height))
      if history.count > depth { history.removeFirst(history.count - depth) }
    }
    stationaryPixels = nil
    self.current = next
    self.last = source
    return true
  }

  @discardableResult mutating func undo() -> Bool {
    // Verify the entire viewport before changing either edge or the undo stack.
    guard !Task.isCancelled, let change = history.last,
      let image = change.initial ?? (try? change.previous.image.cropSource()) else { return false }
    let previous = change.previous
    history.removeLast()
    if change.atTop {
      upper.removeLast()
      top = previous
    } else {
      lower.removeLast()
      bottom = previous
    }
    stationaryPixels = nil
    current = previous
    last = image
    if let top, let bottom { anchors.removeAll { $0.y < top.y || $0.y > bottom.y } }
    return true
  }

  private static func bitmap(_ width: Int, _ height: Int, draw: (CGContext) throws -> Void) throws -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    return try ScrollPixels.make(width: width, height: height, stride: width * 4, space: space, info: info) { bytes in
      guard let c = CGContext(data: bytes, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: space, bitmapInfo: info.rawValue) else { throw StitchError.render }
      c.setBlendMode(.copy)
      try draw(c)
      c.flush()
    }
  }

  private static func ribbon(_ a: CGImage, _ b: CGImage, _ delta: Int) throws -> CGImage {
    let mid = a.height / 2
    let seam = (a.height + delta) / 2
    let first = seam - mid
    return try bitmap(a.width, delta) { c in
      c.interpolationQuality = .none
      func copy(_ image: CGImage, row: Int, length: Int, y: Int) throws {
        guard length > 0 else { return }
        guard let slice = image.cropping(to: CGRect(x: 0, y: row, width: a.width, height: length))
        else { throw StitchError.render }
        c.draw(slice, in: CGRect(x: 0, y: y, width: a.width, height: length))
      }
      try copy(a, row: mid, length: first, y: delta - first)
      try copy(b, row: seam - delta, length: delta - first, y: 0)
    }
  }

  // The order and the two half-viewport seams must be identical in the
  // preview, the editable image and the PNG. Decode one strip at a time.
  private func visit(_ consume: (ScrollArchive, Int) throws -> Void) throws {
    guard let top, let bottom else { throw StitchError.render }
    let w = top.image.width, h = top.image.height, mid = h / 2
    var offset = 0
    func piece(_ strip: ScrollArchive) throws {
      try Task.checkCancellation()
      try autoreleasepool { try consume(strip, offset) }
      offset += strip.height
    }
    func edge(_ frame: Frame, row: Int, rows: Int) throws {
      let source = try frame === current ? last : frame.image.cropSource()
      guard let slice = source?.cropping(to: CGRect(x: 0, y: row, width: w, height: rows))
      else { throw StitchError.render }
      try piece(ScrollArchive(slice, compress: false))
    }
    try edge(top, row: 0, rows: mid)
    for strip in upper.reversed() { try piece(strip) }
    for strip in lower { try piece(strip) }
    try edge(bottom, row: mid, rows: h - mid)
    guard offset == height else { throw StitchError.render }
  }

  func rendered(preview: Bool = false) throws -> CGImage {
    guard let w = top?.image.width else { throw StitchError.render }
    let scale = preview ? min(1, 352 / CGFloat(w), 1192 / CGFloat(height)) : 1
    let width = max(1, Int((CGFloat(w) * scale).rounded()))
    let rows = max(1, Int((CGFloat(height) * scale).rounded()))
    return try Self.bitmap(width, rows) { c in
      c.interpolationQuality = preview ? .low : .none
      try visit { strip, offset in
        let start = offset * rows / height
        let end = (offset + strip.height) * rows / height
        if end > start { c.draw(try strip.image(), in: CGRect(x: 0, y: rows - end, width: width, height: end - start)) }
      }
    }
  }

  @concurrent func overview() async throws -> CGImage { try rendered(preview: true) }
  @concurrent func finish() async throws -> CGImage {
    guard let width = top?.image.width else { throw StitchError.render }
    if width * height <= 1_048_576 { return try rendered() }
    var blocks = [ScrollArchive.Block]()
    try visit { strip, _ in try blocks.append(contentsOf: strip.rgbaBlocks()) }
    return try ScrollDocument.image(width: width, height: height, blocks: blocks)
  }
  @concurrent func png() async throws -> Data {
    guard let width = top?.image.width else { throw StitchError.render }
    let rowBytes = width * 4
    let rows = min(height, max(1, (512 << 10) / rowBytes))
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(data: nil, width: width, height: rows, bitsPerComponent: 8,
        bytesPerRow: rowBytes, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let data = context.data else { throw StitchError.render }
    defer { withExtendedLifetime(context) {} }
    context.interpolationQuality = .none
    context.setBlendMode(.copy)
    let bytes = UnsafeRawBufferPointer(start: data, count: rows * rowBytes)
    return try PNGScanlines.rendered(width: width, height: height, storage: .delivery) { writer in
      try visit { strip, _ in
        let image = try strip.image()
        for y in stride(from: 0, to: image.height, by: rows) {
          context.draw(image, in: CGRect(x: 0, y: rows - image.height + y, width: width, height: image.height))
          context.flush()
          try writer.append(bytes, rowBytes: rowBytes, rows: min(rows, image.height - y))
        }
      }
    }
  }
}
