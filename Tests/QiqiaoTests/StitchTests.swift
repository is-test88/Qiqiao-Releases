import AppKit
import CoreGraphics
import Foundation
import Testing

@testable import Qiqiao

private func frame(
  _ y: Int, height: Int = 240, bars: Bool = false, period: Int = 0, fixed: Set<Int> = []
) throws
  -> CGImage
{
  let w = 192
  let c = try #require(
    CGContext(
      data: nil, width: w, height: height, bitsPerComponent: 8, bytesPerRow: w * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  let bytes = try #require(c.data).assumingMemoryBound(to: UInt8.self)
  for j in 0..<height {
    let line = period == 0 ? y + j : (y + j) % period
    for x in 0..<w {
      let a = (j * w + x) * 4
      let value = UInt8(truncatingIfNeeded: line * 17 + x * 7 + line * line * (x / 4 + 3))
      let col: UInt8 = fixed.contains(j) || (bars && (j < 20 || j >= height - 20)) ? 246 : value
      bytes[a] = col
      bytes[a + 1] = col
      bytes[a + 2] = col
      bytes[a + 3] = 255
    }
  }
  return try #require(c.makeImage())
}
@Test func verticalJoin() throws {
  var s = Stitch()
  for i in [0, 61, 133, 207] { _ = try s.append(frame(i, bars: true)) }
  let result = try s.rendered()
  let target = try frame(0, height: 447, bars: true)
  #expect(result.height == 447)
  #expect(result.dataProvider?.data as Data? == target.dataProvider?.data as Data?)
  s.undo()
  #expect(s.height == 373)
}
@Test func unreliableMotionDoesNotCommit() throws {
  var s = Stitch()
  _ = try s.append(frame(100))
  let changed = try s.append(frame(100))
  #expect(!changed)
  #expect(throws: StitchError.ambiguous) { _ = try s.append(frame(54)) }
  #expect(throws: StitchError.changedSize) { _ = try s.append(frame(110, height: 180)) }
  #expect(s.count == 1)
}
@Test func repeatedAndBudget() throws {
  var s = Stitch()
  _ = try s.append(frame(0, period: 20))
  #expect(throws: StitchError.ambiguous) { _ = try s.append(frame(9, period: 20)) }
  var limited = Stitch()
  limited.budget = 192 * 240
  _ = try limited.append(frame(0))
  #expect(throws: StitchError.limit) { _ = try limited.append(frame(30)) }
  #expect(limited.count == 1)
}

@Test func manualStitchDistancesOnlyPreviewAmbiguousOffsets() async throws {
  var s = Stitch()
  let first = try frame(0, period: 20), next = try frame(9, period: 20)
  _ = try s.append(first)
  #expect(throws: StitchError.ambiguous) { _ = try s.append(next) }
  let distances = try await s.manualDistances(next)
  #expect(distances == [9, 29, 49, 69, 89, 109])
  for value in distances { _ = try s.seamPreview(next, delta: value) }
  #expect(s.count == 1 && s.height == 240 && s.last === first)
  let same = try await s.manualDistances(first)
  #expect(same.isEmpty)
  try s.appendManual(next, delta: 49)
  #expect(s.height == 289)
  s.undo()
  #expect(s.last === first && s.height == 240)
}

@Test func manualStitchSingleSuggestionNeverCommits() async throws {
  for period in [0, 120] {
    var s = Stitch()
    _ = try s.append(frame(0, period: period))
    let next = try frame(9, period: period)
    let options = try await s.manualDistances(next)
    #expect(options == [9])
    _ = try s.seamPreview(next, delta: 9)
    #expect(s.count == 1)
  }
}

@Test func manualStitchDenseRowsStayManualAndNeverOfferTruncatedSets() async throws {
  for (height, period) in [(240, 10), (1408, 88), (1500, 88), (8192, 64), (8192, 60)] {
    let shift = period / 2
    var s = Stitch()
    let first = try frame(0, height: height, period: period)
    let next = try frame(shift, height: height, period: period)
    _ = try s.append(first)
    #expect(throws: StitchError.ambiguous) { _ = try s.append(next) }
    let expected = Array(stride(from: shift, through: height / 2, by: period))
    if expected.count > 64 {
      await #expect(throws: StitchError.ambiguous) { _ = try await s.manualDistances(next) }
    } else {
      let options = try await s.manualDistances(next)
      #expect(options == expected)
    }
    _ = try s.seamPreview(next, delta: shift)
    #expect(s.count == 1 && s.last === first && s.height == height)
  }
}

@Test func manualStitchAlternativesRespectRemainingHeight() async throws {
  var s = Stitch()
  let first = try frame(0, height: 8000, period: 1000)
  let next = try frame(90, height: 8000, period: 1000)
  _ = try s.append(first)
  for _ in 0..<5 { try s.appendManual(first, delta: 4000) }
  try s.appendManual(first, delta: 2910)
  let distances = try await s.manualDistances(next)
  #expect(distances == [90, 1090])
  try s.appendManual(next, delta: 1090)
  #expect(s.height == 32000)
  await #expect(throws: StitchError.limit) { _ = try await s.manualDistances(first) }
}

// Sparse minimum-error baseline intentionally omits runner-up and dense checks.
private func minimumError(_ a: ScanLines, _ b: ScanLines) -> Int {
  let h = a.height
  let n = ScanLines.columns
  let edge = h / 8
  var best = Int.max
  var shift = 0
  for d in 0...h / 2 {
    var score = 0
    for k in 0..<32 {
      let y = edge + (h - d - 2 * edge - 1) * k / 31
      for x in stride(from: 2, to: n - 2, by: 2) {
        score += min(40, abs(Int(a.pixels[(y + d) * n + x]) - Int(b.pixels[y * n + x])))
      }
    }
    if score < best {
      best = score
      shift = d
    }
  }
  return shift
}
@Test func syntheticAmbiguityComparison() throws {
  var wrongBase = 0
  var wrongProduct = 0
  var abstained = 0
  var uniqueCorrect = 0
  var uniqueBase = 0
  for period in [0, 16, 20, 24, 32] {
    let first = try ScanLines(frame(0, bars: true, period: period))
    for delta in [7, 19, 33, 43, 55, 67, 79, 91, 103, 115] {
      let second = try ScanLines(frame(delta, bars: true, period: period))
      let base = minimumError(first, second)
      if period == 0 && base == delta { uniqueBase += 1 }
      if period != 0 && base != delta { wrongBase += 1 }
      do {
        let d = try first.displacement(to: second)
        if period == 0 && d == delta { uniqueCorrect += 1 }
        if period != 0 && d != delta { wrongProduct += 1 }
      } catch StitchError.ambiguous {
        if period != 0 { abstained += 1 }
      }
    }
  }
  print(
    "QQCOMPARE baselineUnique=\(uniqueBase) productUnique=\(uniqueCorrect) baselineWrong=\(wrongBase) productWrong=\(wrongProduct) rejected=\(abstained)"
  )
  #expect(uniqueCorrect == 10)
  #expect(wrongBase > 0)
  #expect(wrongProduct == 0)
  #expect(abstained == 40)
}

@Test func fixedOverlayDoesNotCommitBackgroundAnimation() throws {
  let d = 7
  let span = 240 - 60 - d
  let sampled = Set((0..<32).map { 30 + (span - 1) * $0 / 31 })
  let strips = Set(
    (30..<(30 + span)).filter { !sampled.contains($0) && !sampled.contains($0 - d) }.prefix(
      span / 10))
  var stitch = Stitch()
  _ = try stitch.append(frame(0, bars: true, fixed: strips))
  #expect(throws: StitchError.ambiguous) {
    _ = try stitch.append(frame(d, bars: true, fixed: strips))
  }
  #expect(stitch.count == 1)
  #expect(stitch.height == 240)
  var moving = Stitch()
  _ = try moving.append(frame(0, bars: true))
  #expect(try moving.append(frame(d, bars: true)))
  #expect(moving.height == 247)
}

@Test func repeatedBackgroundBehindAnOverlayCannotAddAnExtraPeriod() throws {
  func image(_ shift: Int, bias: Int) throws -> CGImage {
    let w = 192
    let h = 480
    let context = try #require(
      CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    for y in 0..<h {
      let line = y + shift
      for x in 0..<w {
        let k = x / 4
        let value = (line * 83 + line * line * 3 + k * 31 + k * line * 11) % 191
        data[y * w + x] = UInt8((240..<246).contains(y) ? 230 + bias : value)
      }
    }
    return try #require(context.makeImage())
  }
  let first = try image(0, bias: 0)
  var stitch = Stitch()
  _ = try stitch.append(first)
  for bias in 0...2 {
    let next = try image(9, bias: bias)
    #expect(throws: StitchError.ambiguous) { _ = try stitch.append(next) }
    #expect(stitch.height == 480 && stitch.count == 1 && stitch.last === first)
  }
  #expect(try !stitch.append(first))
}

@MainActor @Test func manualSessionPreservesConfirmedFrames() async throws {
  let model = Model()
  let screen = try #require(NSScreen.main)
  let session = LongCapture(model: model, screen: screen)
  model.scrolling = session
  defer { session.close() }
  let first = try frame(0, period: 20)
  let next = try frame(9, period: 20)
  let moved = try await session.collect(first) { true }
  #expect(moved)
  let ignored = try await session.collect(next) { false }
  #expect(!ignored && session.candidate == nil)
  do {
    _ = try await session.collect(next) { true }
    Issue.record("Expected ambiguous match")
  } catch StitchError.ambiguous {
    session.pause("暂停")
  }
  #expect(session.candidate === next)
  session.accept(first, delta: 9)
  #expect(session.stitch.count == 1)
  session.accept(next, delta: 9)
  #expect(session.stitch.height == 249 && session.paused)
  #expect(session.candidate == nil)
  session.accept(next, delta: 9)
  #expect(session.stitch.height == 249)
  session.undo()
  #expect(session.stitch.height == 240)
  #expect(session.stitch.last === first)
}

@Test func longJumpCannotMasqueradeAsShortPeriodicScroll() throws {
  // At 432 px, the 219 px jump lies just outside the auto-append range.
  // A repeat every 122 px makes 97 px look equally good.
  var stitch = Stitch()
  let first = try frame(0, height: 432, period: 122)
  _ = try stitch.append(first)
  let second = try frame(219, height: 432, period: 122)
  #expect(throws: StitchError.ambiguous) { _ = try stitch.append(second) }
  #expect(stitch.count == 1 && stitch.height == 432 && stitch.last === first)
  var control = Stitch()
  _ = try control.append(frame(0, height: 432))
  #expect(try control.append(frame(97, height: 432)))
  #expect(control.height == 529)
}

@Test func overviewTracksCommittedRowsAndUndo() async throws {
  var stitch = Stitch()
  _ = try stitch.append(frame(0, bars: true))
  let initial = try await stitch.overview()
  let first = initial.dataProvider?.data as Data?
  #expect(stitch.addedRows == 0)
  for i in 1...12 {
    try stitch.appendManual(frame(i * 100, bars: true), delta: 100)
    #expect(stitch.addedRows == 100)
  }
  let reduced = try await stitch.overview()
  #expect(reduced.height == 1192 && reduced.width == 159)
  let bytes = try #require(reduced.dataProvider?.data as Data?)
  #expect(stride(from: 3, to: bytes.count, by: 4).allSatisfy { bytes[$0] == 255 })
  for _ in 0..<12 { stitch.undo() }
  let restored = try await stitch.overview()
  #expect(restored.dataProvider?.data as Data? == first)
  #expect(stitch.addedRows == 0)
}

@Test func scrollPreviewAvoidsControlsAndSelectionWhenSpaceAllows() {
  let screen = CGRect(x: -1440, y: 35, width: 1440, height: 845)
  for x in [-1440, -1090, -710] {
    let area = CGRect(x: x, y: 60, width: 710, height: 790)
    let controls = CGRect(x: -1026, y: 45, width: 500, height: 56)
    for aspect in [0.3, 1.0, 15.0] {
      let preview = ScrollPreviewPlacement(selection: area, screen: screen,
        controls: controls, aspect: aspect).frame
      #expect(screen.contains(preview))
      #expect(abs(preview.height - preview.width * aspect) < 0.001)
      #expect(!preview.intersects(controls) && !preview.intersects(area))
    }
  }
}

@Test func streamingScrollCompactsMatchingStepsWithoutLosingRows() throws {
  var stitch = Stitch()
  for offset in stride(from: 0, through: 480, by: 20) {
    let moved = try stitch.append(frame(offset, bars: true), compactAfter: 0)
    #expect(moved && stitch.height == 240 + offset)
  }
  #expect(stitch.count == 7)
  let result = try stitch.rendered()
  let source = try frame(0, height: 720, bars: true)
  #expect(result.dataProvider?.data as Data? == source.dataProvider?.data as Data?)
  let anchor = stitch.last
  _ = try stitch.append(frame(490, bars: true), compactAfter: stitch.count)
  stitch.undo()
  #expect(stitch.last === anchor && stitch.height == 720)
  #expect(throws: StitchError.ambiguous) {
    _ = try stitch.append(frame(860, bars: true), compactAfter: 0)
  }
  #expect(stitch.last === anchor && stitch.height == 720)
}

@Test func streamedJumpNeedsUniqueUnbrokenOverlap() throws {
  var s = Stitch()
  _ = try s.append(frame(0), compactAfter: 0)
  _ = try s.append(frame(152), compactAfter: 0)
  let output = try s.rendered()
  let expected = try frame(0, height: 392)
  #expect(output.dataProvider?.data as Data? == expected.dataProvider?.data as Data?)
  for bad in [try frame(340), try frame(300, fixed: [40]), try frame(140)] {
    #expect(throws: StitchError.ambiguous) { _ = try s.append(bad, compactAfter: 0) }
    #expect(s.height == 392)
  }
  _ = try s.append(frame(192), compactAfter: 0)
  #expect(s.height == 432)
  var repeated = Stitch()
  _ = try repeated.append(frame(0, height: 432, period: 122), compactAfter: 0)
  #expect(throws: StitchError.ambiguous) {
    _ = try repeated.append(frame(219, height: 432, period: 122), compactAfter: 0)
  }
}

@Test func streamedNumberedRowsWithRepeatedSeparators() throws {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  var stitch = Stitch()
  for name in ["a", "b"] {
    let url = root.appendingPathComponent("Tests/Fixtures/scroll-\(name).png")
    let data = try Data(contentsOf: url)
    let image = try #require(NSBitmapImageRep(data: data)?.cgImage)
    _ = try stitch.append(image, compactAfter: 0)
  }
  #expect(stitch.height == 1020)
}

@Test func streamedBurstKeepsFixedBarsOnce() throws {
  var stitch = Stitch()
  for y in [0, 174, 348] {
    _ = try stitch.append(frame(y, height: 320, bars: true), compactAfter: 0)
  }
  let actual = try stitch.rendered()
  let expected = try frame(0, height: 668, bars: true)
  #expect(actual.dataProvider?.data as Data? == expected.dataProvider?.data as Data?)
  #expect(throws: StitchError.ambiguous) {
    _ = try stitch.append(frame(522, height: 320, bars: true, fixed: [72]), compactAfter: 0)
  }
  #expect(stitch.height == 668)
}

@Test func reverseMotionGuidesWithoutDuplicatingContent() async throws {
  var s = Stitch()
  _ = try s.append(frame(0), compactAfter: 0)
  _ = try s.append(frame(90), compactAfter: 0)
  let above = try await s.isAboveEnd(frame(35))
  let beyond = try await s.isAboveEnd(frame(150))
  #expect(above && !beyond && s.height == 330)
  _ = try s.append(frame(150), compactAfter: 0)
  #expect(s.height == 390)
}

@Test func streamedNarrowOverlapRequiresDistinctFullColorDetail() throws {
  // Two 150 pt pulses in one display refresh on a 2x screen leave only 40 rows.
  let width = 640
  let c = try #require(CGContext(data: nil, width: width, height: 1240,
    bitsPerComponent: 8, bytesPerRow: width * 4,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  let pixels = try #require(c.data).assumingMemoryBound(to: UInt8.self)
  var seed: UInt32 = 37
  for y in 0..<1240 {
    for x in 0..<width {
      if x.isMultiple(of: 12) { seed = seed &* 1664525 &+ 1013904223 }
      let i = (y * width + x) * 4
      for k in 0..<3 { pixels[i + k] = UInt8(truncatingIfNeeded: seed >> (8 * (k + 1))) }
      pixels[i + 3] = 255
    }
  }
  let source = try #require(c.makeImage())
  let first = try #require(source.cropping(to: CGRect(x: 0, y: 0, width: width, height: 640)))
  let second = try #require(source.cropping(to: CGRect(x: 0, y: 600, width: width, height: 640)))
  var s = Stitch()
  _ = try s.append(first, compactAfter: 0)
  c.setFillColor(gray: 0, alpha: 1)
  c.fill(CGRect(x: 247, y: 611, width: 1, height: 1))
  let corrupt = try #require(c.makeImage()?.cropping(to: CGRect(x: 0, y: 600, width: width, height: 640)))
  #expect(throws: StitchError.ambiguous) { _ = try s.append(corrupt, compactAfter: 0) }
  #expect(s.height == 640)
  _ = try s.append(second, compactAfter: 0)
  let output = try s.rendered()
  #expect(output.height == 1240)
  #expect(output.dataProvider?.data as Data? == source.dataProvider?.data as Data?)
}

@Test func captureToolbarPrefersBelowAndKeepsScrollTailClear() {
  let screen = CGRect(x: -1440, y: 35, width: 1440, height: 845)
  for size in [CGSize(width: 500, height: 56), CGSize(width: 700, height: 42)] {
    func place(_ rect: CGRect) -> CGRect {
      captureToolbarFrame(selection: rect, available: screen, size: size)
    }
    let center = CGRect(x: -990, y: 320, width: 480, height: 300)
    #expect(place(center).midX == center.midX)
    #expect(place(center).maxY == center.minY - 10)
    let low = CGRect(x: -1440, y: 35, width: 720, height: 330)
    #expect(place(low).minY == low.maxY + 10)
    #expect(screen.contains(place(low)))
    for x in [-1440, -500] {
      let tall = CGRect(x: x, y: 35, width: 500, height: 845)
      #expect(!place(tall).intersects(tall))
      #expect(screen.contains(place(tall)))
    }
    #expect(place(screen).maxY == screen.maxY - 10)
    for area in [low, center, screen] {
      let preview = ScrollPreviewPlacement(selection: area, screen: screen,
        controls: place(area), aspect: 10).frame
      #expect(!preview.intersects(place(area)))
    }
  }
}
