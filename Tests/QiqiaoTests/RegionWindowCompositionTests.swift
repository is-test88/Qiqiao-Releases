import AppKit
import Testing

@testable import Qiqiao

private func crossingPlan() throws -> WindowShotPlan {
  let a = CGRect(x: -253, y: -42, width: 253, height: 319)
  let b = CGRect(x: 5, y: 0, width: 273, height: 321)
  let window = WindowSurface(number: 108, pid: 9,
    bounds: CGRect(x: -183.75, y: -22.5, width: 431.2, height: 333))
  return try WindowShotPlan(windows: [window], displays: [
    ShotDisplay(id: 44, frame: a, quartz: a, scale: 1),
    ShotDisplay(id: 45, frame: b, quartz: b, scale: 2),
  ], shadow: true)
}

private func crossingTile(_ tile: WindowShotPlan.Tile) throws -> CGImage {
  let profile = try #require(CGColorSpace(name: tile.display.scale == 1 ? CGColorSpace.sRGB : CGColorSpace.displayP3))
  let context = try #require(CGContext(data: nil, width: tile.width, height: tile.height, bitsPerComponent: 8,
    bytesPerRow: tile.width * 4, space: profile, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  // Non-uniform alpha and high-frequency horizontal edges expose incorrect
  // interpolation at strip boundaries and accidental reuse of an earlier row.
  let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
  for i in 0..<(tile.width * tile.height) {
    bytes[4 * i] = UInt8(truncatingIfNeeded: i * 17) / 2
    bytes[4 * i + 1] = UInt8(truncatingIfNeeded: i / tile.width * 113) / 2
    bytes[4 * i + 2] = UInt8(truncatingIfNeeded: i / 11) / 2
    bytes[4 * i + 3] = UInt8(128 + i % 128)
  }
  return try #require(context.makeImage())
}

@Test func regionMixedDisplayOutputMatchesOnePassRenderingAcrossStripBoundaries() async throws {
  let plan = try crossingPlan()
  let inputs = try plan.tiles.map(crossingTile)
  let image = try await plan.compose(inputs)
  let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
  #expect(image.colorSpace == p3)
  let c = try #require(CGContext(data: nil, width: plan.width, height: plan.height, bitsPerComponent: 8,
    bytesPerRow: plan.width * 4, space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  c.clear(CGRect(x: 0, y: 0, width: plan.width, height: plan.height))
  c.setBlendMode(.copy)
  for (tile, input) in zip(plan.tiles, inputs) {
    c.interpolationQuality = tile.display.scale == 1 ? .high : .none
    c.draw(input, in: tile.destination)
  }
  let reference = try #require(c.makeImage())
  let expected = try #require(reference.dataProvider?.data)
  let actual = try #require(image.dataProvider?.data)
  #expect(CFEqual(expected, actual))
  // A consumer can request crops out of order while a different reader
  // traverses all rows to write a PNG.
  try await withThrowingTaskGroup(of: Void.self) { group in
    for y in [291, 15, 190, 0] {
      group.addTask {
        let box = CGRect(x: 9, y: y, width: plan.width - 16, height: 160)
        let part = try #require(image.cropping(to: box))
        let original = try #require(reference.cropping(to: box))
        func rgba(_ crop: CGImage) throws -> Data {
          let output = try #require(CGContext(data: nil, width: crop.width, height: crop.height,
            bitsPerComponent: 8, bytesPerRow: crop.width * 4, space: p3,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
          output.draw(crop, in: CGRect(origin: .zero, size: box.size))
          let data = try #require(output.data)
          return withExtendedLifetime(output) { Data(bytes: data, count: crop.width * crop.height * 4) }
        }
        let equal = try rgba(part) == rgba(original)
        #expect(equal)
      }
    }
    try await group.waitForAll()
  }
}

@Test @MainActor func regionWindowPreviewNeverPublishesStaleOrPartialTiles() async throws {
  let plan = try crossingPlan()
  var checks = 0
  var pieces = [WindowShotPlan.Segment]()
  await #expect(throws: ShotError.windowChanged) {
    _ = try await WindowShotCapture.execute(plan, check: {
      checks += 1
      if checks == plan.tiles.count + 2 { throw ShotError.windowChanged }
    }, preview: { pieces = $0 }) { try crossingTile($0) }
  }
  #expect(pieces.isEmpty)
  var frames = [CGImage]()
  _ = try await WindowShotCapture.execute(plan, check: {}, preview: { pieces = $0 }) { tile in
    let frame = try crossingTile(tile)
    frames.append(frame)
    return frame
  }
  #expect(pieces.map(\.destination) == plan.tiles.map(\.destination))
  #expect(zip(pieces, frames).allSatisfy { $0.image === $1 })
}
