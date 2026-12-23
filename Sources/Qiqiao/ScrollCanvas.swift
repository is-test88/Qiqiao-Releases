import CoreGraphics
import Foundation

// Document coordinates are relative to the first viewport. Moving through the
// interior updates the tracking frame but never inserts another copy of a row.
struct ScrollCanvas: Sendable {
  private struct Frame: Sendable {
    let image: CGImage
    let lines: ScanLines
    let y: Int
    func distance(to next: CGImage, lines other: ScanLines) throws -> Int {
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
      let down = try match(lines, other, image, next)
      let up = try match(other, lines, next, image)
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
  }
  // Sparse grayscale checkpoints outlive the full-resolution undo cache.
  // A quick rewind rarely lands on an identical viewport. Use sampled
  // landmarks to shortlist candidates before checking their full overlap.
  private struct Anchor: Sendable {
    let y: Int
    let lines: ScanLines
    let samples: [(Int, UInt64)]
    init(_ frame: Frame) {
      y = frame.y
      lines = frame.lines
      let rows = lines.landmarks().compactMap { $0.value >= 0 ? ($0.value, $0.key) : nil }
        .sorted { $0.0 < $1.0 }
      samples = stride(from: 0, to: rows.count, by: max(1, rows.count / 48)).map { rows[$0] }
    }

    func agrees(with keys: [UInt64: Int]) -> Bool {
      var votes = [Int: Int]()
      for (y, key) in samples {
        guard let z = keys[key], z >= 0 else { continue }
        votes[y - z, default: 0] += 1
        if votes[y - z] == 4 { return true }
      }
      return false
    }
  }
  private var anchors: [Anchor] = []
  private var history: [Change] = []
  private var upper: [CGImage] = []
  private var lower: [CGImage] = []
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
  var last: CGImage? { current?.image }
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

  @discardableResult mutating func append(_ image: CGImage) throws -> Bool {
    try Task.checkCancellation()
    guard image.height <= pixelBudget / image.width else { throw StitchError.limit }
    let lines = try ScanLines(image)
    guard let current, let top, let bottom else {
      let first = Frame(image: image, lines: lines, y: 0)
      anchors = [Anchor(first)]
      self.current = first
      self.top = first
      self.bottom = first
      return true
    }
    guard image.width == current.image.width, image.height == current.image.height
    else { throw StitchError.changedSize }
    if let stationaryPixels, stationaryPixels == lines.pixels { return false }
    let distance: Int
    do {
      distance = try current.distance(to: image, lines: lines)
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
        if anchor.agrees(with: keys) {
          try check(anchor.lines, at: anchor.y)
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
    let next = Frame(image: image, lines: lines, y: current.y + distance)
    let atTop = next.y < top.y
    if atTop || next.y > bottom.y {
      let edge = atTop ? top : bottom
      let delta = abs(next.y - edge.y)
      guard height + delta <= pixelBudget / image.width else { throw StitchError.limit }
      // Connect viewport midpoints at the middle of their overlap. Each strip
      // owns its pixels: CGImage.cropping alone would retain the full surface.
      let strip = try Self.ribbon(atTop ? image : edge.image, atTop ? edge.image : image, delta)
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
      history.append(Change(atTop: atTop, previous: edge))
      // Only the undo cache retains old whole viewports. Its eviction never
      // removes output rows or prevents further capture.
      let depth = max(1, min(16, 12_000_000 / image.width / image.height))
      if history.count > depth { history.removeFirst(history.count - depth) }
    }
    stationaryPixels = nil
    self.current = next
    return true
  }

  mutating func undo() {
    guard let change = history.popLast() else { return }
    if change.atTop {
      upper.removeLast()
      top = change.previous
    } else {
      lower.removeLast()
      bottom = change.previous
    }
    stationaryPixels = nil
    current = change.previous
    if let top, let bottom { anchors.removeAll { $0.y < top.y || $0.y > bottom.y } }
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

  func rendered(preview: Bool = false) throws -> CGImage {
    guard let top, let bottom else { throw StitchError.render }
    let w = top.image.width, h = top.image.height, mid = h / 2
    let scale = preview ? min(1, 352 / CGFloat(w), 1192 / CGFloat(height)) : 1
    let width = max(1, Int((CGFloat(w) * scale).rounded()))
    let rows = max(1, Int((CGFloat(height) * scale).rounded()))
    return try Self.bitmap(width, rows) { c in
      c.interpolationQuality = preview ? .low : .none
      var offset = 0
      func draw(_ image: CGImage?) throws {
        try Task.checkCancellation()
        guard let image else { throw StitchError.render }
        let start = offset * rows / height
        offset += image.height
        let end = offset * rows / height
        if end > start { c.draw(image, in: CGRect(x: 0, y: rows - end, width: width, height: end - start)) }
      }
      try draw(top.image.cropping(to: CGRect(x: 0, y: 0, width: w, height: mid)))
      for strip in upper.reversed() { try draw(strip) }
      for strip in lower { try draw(strip) }
      try draw(bottom.image.cropping(to: CGRect(x: 0, y: mid, width: w, height: h - mid)))
      guard offset == height else { throw StitchError.render }
    }
  }

  @concurrent func overview() async throws -> CGImage { try rendered(preview: true) }
  @concurrent func finish() async throws -> CGImage { try rendered() }
  @concurrent func png() async throws -> Data {
    let image = try rendered()
    try Task.checkCancellation()
    return try Flatten.encodePNG(image)
  }
}
