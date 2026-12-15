import CoreGraphics
import Foundation
import Testing

@testable import Qiqiao

private func manualFrame(_ tag: UInt8, w: Int = 101, h: Int = 193) throws -> CGImage {
  let context = try #require(
    CGContext(
      data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
  for y in 0..<h {
    for x in 0..<w {
      let i = (y * w + x) * 4
      bytes[i] = tag
      bytes[i + 1] = UInt8(truncatingIfNeeded: y)
      bytes[i + 2] = UInt8(truncatingIfNeeded: x)
      bytes[i + 3] = 255
    }
  }
  return try #require(context.makeImage())
}

private func manualBytes(_ image: CGImage) throws -> Data {
  try #require(image.dataProvider?.data as Data?)
}

@Test func manualStitchPreviewMatchesShortAndLongScrollPixels() throws {
  for h in [96, 193, 480] {
    var stitch = Stitch()
    _ = try stitch.append(manualFrame(1, h: h))
    let radius = min(h / 4, 96)
    var prior = Data()
    for delta in [1, 2, 1, h / 2, 3] {
      let tag = UInt8(stitch.count + 1)
      let next = try manualFrame(tag, h: h)
      let original = stitch.height
      let center = original - h + (h + delta) / 2
      let preview = try stitch.seamPreview(next, delta: delta)
      #expect(stitch.height == original && stitch.count == Int(tag) - 1)
      #expect(preview.width == next.width && preview.height == 2 * radius)
      let bytes = try manualBytes(preview)
      let stride = 4 * next.width
      #expect(bytes[(radius - 1) * stride] == tag - 1)
      #expect(bytes[radius * stride] == tag)
      #expect(bytes[radius * stride + 1] == UInt8(truncatingIfNeeded: (h - delta) / 2))
      if tag == 4 { #expect(bytes[0] == 1) }
      prior = try manualBytes(stitch.rendered())
      try stitch.appendManual(next, delta: delta)
      #expect(stitch.height == original + delta)
      let full = try manualBytes(stitch.rendered())
      #expect(bytes == full[(center - radius) * stride..<(center + radius) * stride])
    }
    stitch.undo()
    #expect(stitch.count == 5 && stitch.height == h + 4 + h / 2)
    #expect(try manualBytes(stitch.rendered()) == prior)
  }
}

@Test func manualStitchRejectsInvalidAndOversizedWithoutMutation() throws {
  var s = Stitch()
  let frame = try manualFrame(1)
  func reject(_ expected: StitchError, _ image: CGImage, _ delta: Int) {
    let count = s.count
    let height = s.height
    #expect(throws: expected) { _ = try s.seamPreview(image, delta: delta) }
    #expect(throws: expected) { try s.appendManual(image, delta: delta) }
    #expect(s.height == height && s.count == count)
  }
  reject(.ambiguous, frame, 1)
  _ = try s.append(frame)
  for d in [Int.min, -1, 0, 97, Int.max] { reject(.ambiguous, frame, d) }
  reject(.changedSize, try manualFrame(2, w: 100), 1)
  reject(.changedSize, try manualFrame(2, h: 192), 1)
  s.budget = frame.width * frame.height * 2 - 1
  reject(.limit, frame, 1)
  s.budget = 48_000_000
  for _ in 1..<80 { try s.appendManual(frame, delta: 1) }
  reject(.limit, frame, 1)
  s = Stitch()
  let tall = try manualFrame(2, h: 8000)
  _ = try s.append(tall)
  for _ in 0..<6 { try s.appendManual(tall, delta: 4000) }
  #expect(s.height == 32000)
  reject(.limit, tall, 1)
}

@Test func manualStitchCancelledTaskPreservesFirstFrame() async throws {
  let frame = try manualFrame(1)
  var s = Stitch()
  _ = try s.append(frame)
  let task = Task { [s] in
    var copy = s
    withUnsafeCurrentTask { $0?.cancel() }
    await #expect(throws: CancellationError.self) { _ = try await copy.manualDistances(frame) }
    #expect(throws: CancellationError.self) { _ = try copy.seamPreview(frame, delta: 1) }
    #expect(throws: CancellationError.self) { try copy.appendManual(frame, delta: 1) }
    #expect(copy.count == 1 && copy.height == frame.height)
  }
  await task.value
}

@Test func stitchedCropOutlivesCaptureAndSourceImage() throws {
  let crop = try autoreleasepool {
    var stitch = Stitch()
    _ = try stitch.append(manualFrame(37))
    return try #require(stitch.rendered().cropping(to: CGRect(x: 5, y: 17, width: 6, height: 4)))
  }
  let context = try #require(CGContext(data: nil, width: 6, height: 4, bitsPerComponent: 8,
    bytesPerRow: 24, space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.draw(crop, in: CGRect(x: 0, y: 0, width: 6, height: 4))
  let bytes = try manualBytes(#require(context.makeImage()))
  #expect(Array(bytes.prefix(4)) == [37, 17, 5, 255])
  #expect(Array(bytes.suffix(4)) == [37, 20, 10, 255])
}
