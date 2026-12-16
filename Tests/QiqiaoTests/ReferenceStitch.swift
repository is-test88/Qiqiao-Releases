// Historical single-direction baseline for offline comparisons only.
import Foundation
import CoreGraphics
#if SWIFT_PACKAGE
@testable import Qiqiao
#endif

struct Stitch: Sendable {
  private struct Segment: Sendable {
    let image: CGImage
    let lines: ScanLines
    let delta: Int
  }
  private var segments: [Segment] = []
  private(set) var height = 0
  var count: Int { segments.count }
  var last: CGImage? { segments.last?.image }
  var budget = 48_000_000
  mutating func append(_ image: CGImage, compactAfter: Int? = nil) throws -> Bool {
    try Task.checkCancellation()
    if let last, last.width != image.width || last.height != image.height {
      throw StitchError.changedSize
    }
    guard image.width <= budget / image.height else { throw StitchError.limit }
    let lines = try ScanLines(image)
    let delta: Int
    if let previous = segments.last?.lines {
      if compactAfter != nil, let last {
        do { delta = try previous.streamedDisplacement(to: lines) }
        catch StitchError.ambiguous {
          delta = try previous.bridge(to: lines, previous: last, next: image)
        }
      } else {
        delta = try previous.displacement(to: lines)
      }
    } else {
      delta = image.height
    }
    if delta == 0 { return false }
    // A stream can produce dozens of near-identical frames per viewport. Only
    // replace the tail if the retained neighbour independently confirms the join.
    if let compactAfter, count >= 2, count > compactAfter,
      let tail = segments.last, tail.delta + delta <= image.height * 2 / 5,
      delta <= remainingHeight,
      (try? segments[count - 2].lines.displacement(to: lines)) == tail.delta + delta {
      try Task.checkCancellation()
      segments[count - 1] = Segment(image: image, lines: lines, delta: tail.delta + delta)
      height += delta
      return true
    }
    try checkCapacity(image, delta: delta)
    try commit(image, lines: lines, delta: delta)
    return true
  }

  static let maximumHeight = 32_000
  private var remainingHeight: Int { Self.maximumHeight - height }

  private func checkCapacity(_ image: CGImage, delta: Int) throws {
    guard count < 80, image.width <= budget / image.height / (count + 1), delta <= remainingHeight
    else { throw StitchError.limit }
  }

  func validateManual(_ image: CGImage, delta: Int) throws {
    try Task.checkCancellation()
    guard let last else { throw StitchError.ambiguous }
    guard last.width == image.width, last.height == image.height else {
      throw StitchError.changedSize
    }
    guard (1...image.height / 2).contains(delta) else { throw StitchError.ambiguous }
    try checkCapacity(image, delta: delta)
  }

  @concurrent func manualDistances(_ image: CGImage) async throws -> [Int] {
    try validateManual(image, delta: 1)
    guard let previous = segments.last?.lines else { return [] }
    let next = try ScanLines(image)
    guard previous.pixels != next.pixels else { return [] }
    var distances = [Int]()
    // A manual review runs once off the main actor. Cover rows as short as
    // 64 px at the largest supported height. Never return a truncated list.
    try previous.visitMatches(to: next, excluding: nil, checks: 64) { distance in
      if distance <= remainingHeight { distances.append(distance) }
    }
    try Task.checkCancellation()
    return distances
  }

  private mutating func commit(_ image: CGImage, lines: ScanLines, delta: Int) throws {
    try Task.checkCancellation()
    segments.append(.init(image: image, lines: lines, delta: delta))
    height += delta
  }

  mutating func appendManual(_ image: CGImage, delta: Int) throws {
    try validateManual(image, delta: delta)
    try commit(image, lines: ScanLines(image), delta: delta)
  }

  func seamPreview(_ image: CGImage, delta: Int) throws -> CGImage {
    try validateManual(image, delta: delta)
    let h = image.height
    let radius = min(96, h / 4)
    let seam = height - h + (h + delta) / 2
    return try render(rows: (seam - radius)..<(seam + radius), candidate: (image, delta))
  }
  mutating func undo() {
    if count > 1 { height -= segments.removeLast().delta }
  }
  func rendered() throws -> CGImage {
    try render(rows: 0..<height)
  }

  var addedRows: Int { count > 1 ? segments.last?.delta ?? 0 : 0 }

  @concurrent func overview() async throws -> CGImage {
    guard let last else { throw StitchError.render }
    let ratio = min(1, 352 / CGFloat(last.width), 1192 / CGFloat(height))
    return try render(rows: 0..<height, scale: ratio)
  }

  // A short last scroll can leave earlier frames visible above the seam. Clip every
  // contributing strip to the requested rows without allocating the full output.
  private func render(rows: Range<Int>, candidate: (image: CGImage, delta: Int)? = nil, scale: CGFloat = 1) throws
    -> CGImage
  {
    try Task.checkCancellation()
    guard let last else { throw StitchError.render }
    let w = last.width
    let h = last.height
    let width = max(1, Int((CGFloat(w) * scale).rounded()))
    let outputHeight = max(1, Int((CGFloat(rows.count) * scale).rounded()))
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    return try ScrollPixels.make(width: width, height: outputHeight, stride: 4 * width,
      space: space, info: info) { bytes in
      guard let c = CGContext(data: bytes, width: width, height: outputHeight,
        bitsPerComponent: 8, bytesPerRow: 4 * width, space: space, bitmapInfo: info.rawValue)
      else { throw StitchError.render }
      c.interpolationQuality = scale == 1 ? .none : .low
      func boundary(_ row: Int) -> Int {
        (rows.upperBound - row) * outputHeight / rows.count
      }
      func draw(_ image: CGImage, from start: Int, to end: Int, top: Int) throws {
        let lower = max(rows.lowerBound, top + start)
        let upper = min(rows.upperBound, top + end)
        guard lower < upper else { return }
        guard
          let strip = image.cropping(
            to: CGRect(x: 0, y: lower - top, width: w, height: upper - lower))
        else { throw StitchError.render }
        let y = boundary(upper)
        let span = boundary(lower) - y
        if span > 0 { c.draw(strip, in: CGRect(x: 0, y: y, width: width, height: span)) }
      }
      var top = 0
      var start = 0
      for (i, segment) in segments.enumerated() {
        try Task.checkCancellation()
        let next = i + 1 < count ? segments[i + 1].delta : candidate?.delta
        let end = next.map { (h + $0) / 2 } ?? h
        try draw(segment.image, from: start, to: end, top: top)
        if let next {
          top += next
          start = end - next
        }
      }
      if let candidate {
        try Task.checkCancellation()
        try draw(candidate.image, from: start, to: h, top: top)
      }
      try Task.checkCancellation()
      c.flush()
    }
  }
  // Reverse matches guide the user only. Never advance the output or
  // infer a missing strip by summing wheel deltas.
  @concurrent func isAboveEnd(_ image: CGImage) async throws -> Bool {
    guard let tail = segments.last else { return false }
    let current = try ScanLines(image)
    do { return try current.streamedDisplacement(to: tail.lines) > 0 }
    catch StitchError.ambiguous { return false }
  }

  @concurrent func adding(_ image: CGImage, compactAfter: Int? = nil) async throws -> Stitch {
    var next = self
    _ = try next.append(image, compactAfter: compactAfter)
    return next
  }
  @concurrent func finish() async throws -> CGImage { try rendered() }
}
