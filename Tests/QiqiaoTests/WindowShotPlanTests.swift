import CoreGraphics
import Foundation
import Testing

@testable import Qiqiao

struct WindowShotPlanTests {
  private func panel(_ id: UInt32, _ rect: CGRect, _ scale: CGFloat = 1) -> ShotDisplay {
    ShotDisplay(
      id: id,
      frame: CGRect(x: rect.minX, y: 100 - rect.maxY, width: rect.width, height: rect.height),
      quartz: rect, scale: scale)
  }

  private func window(_ id: UInt32, _ bounds: CGRect) -> WindowSurface {
    WindowSurface(number: id, pid: 123, bounds: bounds)
  }

  private func image(_ tile: WindowShotPlan.Tile, red: CGFloat, alpha: CGFloat) throws -> CGImage {
    let context = try #require(
      CGContext(
        data: nil, width: tile.width, height: tile.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: red, green: 0, blue: 1 - red, alpha: alpha)
    context.fill(CGRect(x: 0, y: 0, width: tile.width, height: tile.height))
    return try #require(context.makeImage())
  }

  @Test func negativeCoordinatesMixedScaleGapAndAlpha() async throws {
    let left = panel(1, CGRect(x: -100, y: -50, width: 100, height: 100))
    let right = panel(2, CGRect(x: 20, y: 0, width: 100, height: 100), 2)
    let unrelated = panel(3, CGRect(x: 120, y: 0, width: 100, height: 100), 3)
    let top = window(1, CGRect(x: -15, y: -20, width: 20, height: 10))
    let bottom = window(2, CGRect(x: 20, y: 10, width: 10, height: 10))
    let plan = try WindowShotPlan(
      windows: [bottom, top], displays: [left, unrelated, right], shadow: false)
    #expect(plan.width == 90 && plan.height == 80)
    #expect(plan.tiles.map(\.windows) == [[top], [bottom]])
    #expect(plan.tiles.map(\.width) == [15, 20])
    #expect(plan.tiles.map(\.height) == [10, 20])
    #expect(plan.tiles[0].source == CGRect(x: 85, y: 30, width: 15, height: 10))
    #expect(plan.tiles[0].destination == CGRect(x: 0, y: 60, width: 30, height: 20))
    #expect(plan.tiles[1].source == CGRect(x: 0, y: 10, width: 10, height: 10))
    #expect(plan.tiles[1].destination == CGRect(x: 70, y: 0, width: 20, height: 20))
    let a = try image(plan.tiles[0], red: 1, alpha: 0.5)
    let b = try image(plan.tiles[1], red: 0, alpha: 1)
    let composed = try await plan.compose([a, b])
    #expect(composed.width == 90 && composed.height == 80)
    let data = try #require(composed.dataProvider?.data)
    let bytes = try #require(CFDataGetBytePtr(data))
    func pixel(_ x: Int, _ y: Int) -> [UInt8] {
      let p = bytes.advanced(by: y * composed.bytesPerRow + x * 4)
      return Array(UnsafeBufferPointer(start: p, count: 4))
    }
    withExtendedLifetime(data) {
      #expect(pixel(10, 10) == [128, 0, 0, 128])
      #expect(pixel(80, 70) == [0, 0, 255, 255])
      #expect(pixel(45, 40) == [0, 0, 0, 0])
      #expect(pixel(10, 70) == [0, 0, 0, 0])
    }
    await #expect(throws: ShotError.changed) { try await plan.compose([a]) }
    await #expect(throws: ShotError.changed) { try await plan.compose([b, a]) }
  }

  @Test func spansScreensAndRoundsToNativePixelGrid() throws {
    let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
    let left = panel(1, bounds.offsetBy(dx: -100, dy: 0))
    let right = panel(2, bounds, 2)
    let mirror = panel(3, bounds)
    let crossing = window(1, CGRect(x: -5, y: 10, width: 10.25, height: 10))
    let extra = window(2, CGRect(x: 2, y: 11, width: 1, height: 1))
    let plan = try WindowShotPlan(
      windows: [crossing, extra], displays: [left, mirror, right], shadow: false)
    #expect(plan.tiles.map(\.display) == [left, right])
    #expect(plan.tiles.map(\.windows) == [[crossing], [crossing, extra]])
    #expect(plan.tiles.map(\.width) == [5, 11])
    #expect(plan.width == 21 && plan.height == 20)
    #expect(plan.tiles[0].destination.maxX == plan.tiles[1].destination.minX)
    #expect(plan.tiles[1].source == CGRect(x: 0, y: 10, width: 5.5, height: 10))
  }

  @Test func shadowUsesPointsAndClipsToScreens() throws {
    let screen = panel(1, CGRect(x: 0, y: 0, width: 200, height: 200), 2)
    let target = window(1, CGRect(x: 10, y: 60, width: 20, height: 10))
    let plan = try WindowShotPlan(windows: [target], displays: [screen], shadow: true)
    #expect(plan.width == 140 && plan.height == 180)
    #expect(plan.tiles.first?.source == CGRect(x: 0, y: 20, width: 70, height: 90))
  }

  @Test func shadowAloneNeverAddsADisplayOrIncreasesResolution() throws {
    let left = panel(1, CGRect(x: 0, y: 0, width: 200, height: 200))
    let right = panel(2, CGRect(x: 200, y: 0, width: 200, height: 200), 2)
    let target = window(1, CGRect(x: 170, y: 60, width: 30, height: 30))
    let plan = try WindowShotPlan(windows: [target], displays: [left, right], shadow: true)
    #expect(plan.tiles.count == 1)
    #expect(plan.width == 70 && plan.height == 110)
  }

  @Test func rejectsInvalidOrMissingWindowsAndBudgetOverflow() throws {
    let bounds = CGRect(x: 0, y: 0, width: 10_000, height: 5_000)
    let first = panel(1, bounds)
    let selected = window(1, bounds)
    func plan(_ windows: [WindowSurface], _ displays: [ShotDisplay]) throws -> WindowShotPlan {
      try WindowShotPlan(windows: windows, displays: displays, shadow: false)
    }
    #expect(try plan([selected], [first]).width == 10_000)
    #expect(throws: ShotError.invalid) { try plan([], [first]) }
    #expect(throws: ShotError.invalid) { try plan([window(1, .null)], [first]) }
    #expect(throws: ShotError.invalid) { try plan([selected, selected], [first]) }
    #expect(throws: ShotError.changed) { try plan([selected], []) }
    #expect(throws: ShotError.changed) { try plan([selected], [panel(1, bounds, .nan)]) }
    #expect(throws: ShotError.size) { try plan([selected], [panel(1, bounds, 2)]) }
    let far = CGRect(x: 100_000, y: 0, width: 2, height: 1000)
    let distant = window(2, far)
    #expect(throws: ShotError.changed) { try plan([selected, distant], [first]) }
    #expect(throws: ShotError.size) {
      try plan(
        [window(1, CGRect(x: 0, y: 0, width: 1, height: 1)), distant], [first, panel(2, far)])
    }
  }
}
