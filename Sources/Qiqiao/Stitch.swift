import CoreGraphics
import Foundation
import Darwin

// Publish only after the producer (including its bitmap context) is done.
// The last image or crop, not the capture window, owns the anonymous pages.
enum ScrollPixels {
  static func make(width: Int, height: Int, stride: Int, space: CGColorSpace,
    info: CGBitmapInfo, fill: (UnsafeMutableRawPointer) throws -> Void) throws -> CGImage {
    guard width > 0, height > 0, stride / 4 >= width, height <= Int.max / stride
    else { throw StitchError.limit }
    let size = stride * height
    guard let bytes = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
      bytes != MAP_FAILED else { throw StitchError.render }
    var transferred = false
    defer { if !transferred { munmap(bytes, size) } }
    try fill(bytes)
    guard let provider = CGDataProvider(dataInfo: nil, data: bytes, size: size,
      releaseData: { _, data, count in munmap(UnsafeMutableRawPointer(mutating: data), count) })
    else { throw StitchError.render }
    transferred = true
    guard let image = CGImage(width: width, height: height, bitsPerComponent: 8,
      bitsPerPixel: 32, bytesPerRow: stride, space: space, bitmapInfo: info,
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { throw StitchError.render }
    return image
  }
}

enum StitchError: Error, Equatable {
  case changedSize, ambiguous, limit, render
}

struct ScanLines: Sendable {
  let height: Int
  let pixels: [UInt8]
  static let minimumPixels = 96
  static let columns = 48
  init(_ image: CGImage) throws {
    let w = Self.columns
    let h = image.height
    guard h >= Self.minimumPixels, h <= 8192, image.width >= Self.minimumPixels else { throw StitchError.changedSize }
    guard
      let context = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
    else { throw StitchError.render }
    context.interpolationQuality = .low
    context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let bytes = context.data else { throw StitchError.render }
    height = h
    pixels = Array(
      UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: w * h))
  }
  // Automatic matching stops at the first competitor. Manual review needs all
  // plausible distances and discards the entire list on budget exhaustion.
  fileprivate func visitMatches(
    to new: ScanLines, excluding offset: Int?, checks: Int = 8, visit: (Int) throws -> Void
  ) throws {
    let h = height
    let edge = h / 8
    let n = Self.columns
    // Repeated content can make a long jump look perfect when it skips an overlay.
    // Probe other offsets independently, then verify across their full overlap.
    // Bound dense work even on a nearly blank document with many plausible matches.
    var remaining = checks
    for candidate in 1...(h / 2) where candidate != offset {
      if candidate % 64 == 0 { try Task.checkCancellation() }
      let span = h - candidate - 2 * edge
      var failures = 0
      for k in 0..<16 {
        let y = edge + (span - 1) * (2 * k + 1) / 32
        let b = y * n
        let a = b + candidate * n
        var error = 0
        for x in stride(from: 2, to: n - 2, by: 4) {
          error += abs(Int(pixels[a + x]) - Int(new.pixels[b + x]))
          if error > 22 { break }
        }
        if error > 22 { failures += 1 }
        if failures > 3 { break }
      }
      guard failures <= 3 else { continue }
      guard remaining > 0 else { throw StitchError.ambiguous }
      remaining -= 1
      var mismatch = 0
      var zones = 0
      for y in edge..<(edge + span) {
        let b = y * n
        let a = b + candidate * n
        var error = 0
        var contrast = 0
        for x in 2..<(n - 2) {
          error += abs(Int(pixels[a + x]) - Int(new.pixels[b + x]))
          if error > 88 { break }
          if abs(Int(new.pixels[b + x]) - Int(new.pixels[b + n + x])) > 8 { contrast += 1 }
        }
        if error > 88 {
          mismatch += 1
        } else if contrast >= 4 {
          zones |= 1 << ((y - edge) * 4 / span)
        }
        if mismatch * 8 > span { break }
      }
      if mismatch * 8 <= span && zones.nonzeroBitCount >= 2 { try visit(candidate) }
    }
  }

  // Large jumps are never appended automatically. Repeating cards may still alias a
  // shorter jump. Look for a stronger or tied explanation on identical rows,
  // keeping at least 1/8 viewport interior overlap, and veto the shorter jump.
  private func rejectLongAlias(to new: ScanLines, offset: Int) throws {
    let n = Self.columns, edge = height / 8
    var budget = 8
    for d in (height / 2 + 1)...(height * 5 / 8) {
      if d % 64 == 0 { try Task.checkCancellation() }
      let span = height - d - 2 * edge
      var misses = 0
      for k in 0..<16 {
        let row = (edge + span * (2 * k + 1) / 32) * n
        for x in stride(from: n / 8, to: n * 7 / 8, by: 4) {
          if abs(Int(pixels[row + d*n + x]) - Int(new.pixels[row + x])) > 4 {
            misses += 1
            break
          }
        }
        if misses > 1 { break }
      }
      guard misses <= 1 else { continue }
      guard budget > 0 else { throw StitchError.ambiguous }
      budget -= 1
      var near = 0, far = 0, texture = 0
      for y in edge..<(edge + span) {
        for x in 2..<(n - 2) {
          let i = y*n + x
          let value = Int(new.pixels[i])
          near += min(40, abs(Int(pixels[i + offset*n]) - value))
          far += min(40, abs(Int(pixels[i + d*n]) - value))
          if abs(Int(new.pixels[i + n]) - value) > 8 { texture += 1 }
        }
      }
      if texture >= span, far <= near, far <= span * (n - 4) * 2 {
        throw StitchError.ambiguous
      }
    }
  }

  // A wheel burst can move more than half a viewport. A short band may
  // identify a repeated divider rather than the row. Match a whole quarter
  // in both directions, tolerating only tiny grayscale rounding differences.
  private func verifiedJump(to new: ScanLines, top: Int = 0, bottom: Int = 0, narrow: Bool = false) throws -> Int {
    let n = Self.columns, body = height - top - bottom
    // Cropping removes evidence that can distinguish repeating rows. Require
    // a full third of the original viewport as moving evidence in that case.
    let minimum = narrow ? max(36, height / 16) : max(64, height / (top + bottom == 0 ? 4 : 3))
    guard body >= minimum else { throw StitchError.ambiguous }
    var texture = 0, zones = 0
    for i in 0..<((minimum - 1) * n) {
      if abs(Int(new.pixels[top * n + i]) - Int(new.pixels[top * n + i + n])) > 8 {
        texture += 1
        zones |= 1 << (i * 4 / (minimum * n))
      }
    }
    guard texture >= 24, zones.nonzeroBitCount >= 2 else { throw StitchError.ambiguous }
    func agrees(_ a: Int, _ b: Int, rows: Int) -> Bool {
      for i in 0..<(rows * n) {
        if abs(Int(pixels[(top + a) * n + i]) - Int(new.pixels[(top + b) * n + i])) > 2 { return false }
      }
      return true
    }
    var match: Int?
    var budget = height * 12
    for y in 0...(body - minimum) {
      if y % 32 == 0 { try Task.checkCancellation() }
      // Bound work on near-blank regions. Probe rows throughout the band first.
      var possible = true
      for k in 0..<16 where !agrees(y + minimum * k / 16, minimum * k / 16, rows: 1) {
        possible = false
        break
      }
      guard possible else { continue }
      budget -= minimum
      guard budget >= 0 else { throw StitchError.ambiguous }
      if agrees(y, 0, rows: minimum) {
        guard match == nil else { throw StitchError.ambiguous }
        match = y
      }
    }
    guard let delta = match, delta > height / 2,
      (height - delta) / 2 > max(top, bottom),
      agrees(delta, 0, rows: body - delta)
    else { throw StitchError.ambiguous }
    for y in 1...(body - minimum) {
      if y % 32 == 0 { try Task.checkCancellation() }
      if agrees(delta, y, rows: minimum) { throw StitchError.ambiguous }
    }
    return delta
  }

  // A display refresh may combine two scrolls. With very little overlap, require
  // a unique match in BOTH directions plus a pixel-level check of the entire
  // overlap. Never crop edges in this path or use a grayscale match alone.
  fileprivate func bridge(to new: ScanLines, previous: CGImage, next: CGImage) throws -> Int {
    guard height >= 512, previous.width >= 512 else { throw StitchError.ambiguous }
    let delta = try verifiedJump(to: new, narrow: true)
    let rows = height - delta
    guard rows < height / 4, rows <= 2_000_000 / previous.width else { throw StitchError.ambiguous }
    let w = previous.width
    func strip(_ image: CGImage, y: Int) throws -> CGContext {
      guard let band = image.cropping(to: CGRect(x: 0, y: y, width: w, height: rows)),
        let c = CGContext(data: nil, width: w, height: rows, bitsPerComponent: 8,
          bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw StitchError.render }
      c.draw(band, in: CGRect(x: 0, y: 0, width: w, height: rows))
      return c
    }
    let a = try strip(previous, y: delta), b = try strip(next, y: 0)
    defer { withExtendedLifetime((a, b)) {} }
    guard let lhs = a.data?.assumingMemoryBound(to: UInt8.self),
      let rhs = b.data?.assumingMemoryBound(to: UInt8.self) else { throw StitchError.render }
    var zones = 0
    for y in 0..<rows {
      try Task.checkCancellation()
      for x in 0..<w {
        let i = (y * w + x) * 4
        for k in i..<(i + 3) {
          guard abs(Int(lhs[k]) - Int(rhs[k])) <= 2 else { throw StitchError.ambiguous }
          if x > 0 && abs(Int(lhs[k]) - Int(lhs[k - 4])) > 32 { zones |= 1 << (x * 8 / w) }
        }
      }
    }
    guard zones.nonzeroBitCount >= 3 else { throw StitchError.ambiguous }
    return delta
  }

  func streamedDisplacement(to new: ScanLines) throws -> Int {
    guard new.height == height else { throw StitchError.changedSize }
    if pixels == new.pixels { return 0 }
    do {
      let shift = try displacement(to: new)
      if shift == 0 { return 0 }
      // A skipped frame can alias a short scroll on repeated list rows. The coarse
      // fit tolerates repaints, but streaming must also preserve the distinguishing
      // glyphs and icons. Inspect every sample, including columns the fit ignores.
      let edge = height / 8
      let n = Self.columns
      for row in edge..<(height - edge - shift) {
        if row.isMultiple(of: 64) { try Task.checkCancellation() }
        let start = row * n
        for x in 0..<n {
          if abs(Int(pixels[start + shift * n + x]) - Int(new.pixels[start + x])) > 2 {
            throw StitchError.ambiguous
          }
        }
      }
      return shift
    } catch StitchError.ambiguous {
      do { return try verifiedJump(to: new) }
      catch StitchError.ambiguous {
        // Ignore only contiguous stationary edges. Keep the seam in the moving
        // interior and retain the original frames for rendering and undo.
        let n = Self.columns
        func stationary(_ row: Int) -> Bool {
          let band = (row * n)..<((row + 1) * n)
          return pixels[band].elementsEqual(new.pixels[band])
        }
        var top = 0, bottom = 0
        while top < height / 8 && stationary(top) { top += 1 }
        while bottom < height / 8 && stationary(height - bottom - 1) { bottom += 1 }
        guard max(top, bottom) >= 4 else { throw StitchError.ambiguous }
        return try verifiedJump(to: new, top: top, bottom: bottom)
      }
    }
  }

  // Compare the inner part of the overlap. The outer eighths may contain fixed bars.
  func displacement(to new: ScanLines) throws -> Int {
    guard height == new.height else { throw StitchError.changedSize }
    let h = height
    let edge = h / 8
    let n = Self.columns
    if pixels == new.pixels { return 0 }
    var best = Double.infinity
    var second = Double.infinity
    var offset = 0
    for d in 0...h / 2 {
      if d % 64 == 0 { try Task.checkCancellation() }
      let span = h - d - 2 * edge
      var error = 0
      var bad = 0
      var texture = 0
      for k in 0..<32 {
        let y = edge + (span - 1) * k / 31
        let a = (y + d) * n
        let b = y * n
        var row = 0
        for x in stride(from: 2, to: n - 2, by: 2) {
          row += min(40, abs(Int(pixels[a + x]) - Int(new.pixels[b + x])))
          if abs(Int(new.pixels[b + x]) - Int(new.pixels[b + n + x])) > 6 { texture += 1 }
        }
        if row > 110 { bad += 1 }
        error += row
        if bad > 3 { break }
      }
      guard bad <= 3, texture >= 12 || d == 0 else { continue }
      let cost = Double(error) / 704
      if cost < best {
        second = best
        best = cost
        offset = d
      } else {
        second = min(second, cost)
      }
    }
    if offset == 0, best < 0.55 { return 0 }
    guard offset > 0, best <= 2.4, second - best > 0.48 else { throw StitchError.ambiguous }
    // Dense second pass rejects a local match that would split a moving widget or unrelated page.
    var bad = 0
    var stationary = 0
    var informative = Set<Int>()
    for y in edge..<(h - edge - offset) {
      let a = (y + offset) * n
      let b = y * n
      var row = 0
      // Every column of a row maps to the same quarter. Its maximum contrast
      // preserves the strict threshold while requiring at most one set insertion.
      var contrast = 0
      for x in 2..<(n - 2) {
        let value = Int(new.pixels[b + x])
        row += min(40, abs(Int(pixels[a + x]) - value))
        contrast = max(contrast, abs(value - Int(new.pixels[b + n + x])))
      }
      if contrast > 8 {
        informative.insert((y - edge) * 4 / (h - offset - 2 * edge))
      }
      if row > 160 {
        bad += 1
        // Distinguish local updates from fixed overlays hiding a moving background.
        // Check both endpoints because the same overlay can cover either frame.
        if [a, b].contains(where: { start in
          (2..<(n - 2)).allSatisfy { pixels[start + $0] == new.pixels[start + $0] }
        }) {
          stationary += 1
        }
      }
    }
    guard stationary * 20 < h - offset - 2 * edge else { throw StitchError.ambiguous }
    guard bad * 14 < h - offset - 2 * edge, informative.count >= 2 else {
      throw StitchError.ambiguous
    }
    try visitMatches(to: new, excluding: offset) { _ in throw StitchError.ambiguous }
    try rejectLongAlias(to: new, offset: offset)
    return offset
  }
}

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

  private var remainingHeight: Int { 32000 - height }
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
