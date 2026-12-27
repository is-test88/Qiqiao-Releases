import AppKit
import ScreenCaptureKit
import Testing

@testable import Qiqiao

@MainActor struct WindowShotCaptureTests {
  private let front = WindowSurface(
    number: 7, pid: 101, bounds: CGRect(x: 2, y: 5, width: 10, height: 9))
  private let back = WindowSurface(
    number: 8, pid: 101, bounds: CGRect(x: 9, y: 8, width: 24, height: 7))
  private var displays: [ShotDisplay] {
    [0, 20].map { x in
      let frame = CGRect(x: x, y: 0, width: 20, height: 20)
      return ShotDisplay(id: UInt32(x + 1), frame: frame, quartz: frame, scale: 1)
    }
  }

  private func plan() throws -> WindowShotPlan {
    try WindowShotPlan(windows: [front, back], displays: displays, shadow: false)
  }

  private func frame(_ tile: WindowShotPlan.Tile, extra: Int = 0) throws -> CGImage {
    try #require(
      CGContext(
        data: nil, width: tile.width + extra, height: tile.height, bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
  }

  @Test func matchesOnlyExactTargetsInQuartzOrder() throws {
    let other = WindowSurface(number: 9, pid: front.pid, bounds: front.bounds)
    let selected = [front, back]
    let ids = try WindowShotCapture.indices(
      for: selected, in: [other, front, other, back], ordered: true)
    #expect(ids == [1, 3])
    let sc = try WindowShotCapture.indices(for: selected, in: [back, other, front], ordered: false)
    #expect(sc == [2, 0])
    let wrongOwner = WindowSurface(number: front.number, pid: 102, bounds: front.bounds)
    let moved = WindowSurface(
      number: front.number, pid: front.pid, bounds: front.bounds.offsetBy(dx: 0.5, dy: 0))
    // During the system opening animation Quartz can still report a rect
    // one point larger than ScreenCaptureKit. Never guess that it has settled.
    let animating = WindowSurface(number: front.number, pid: front.pid,
                                  bounds: front.bounds.insetBy(dx: -1, dy: -1))
    for actual in [
      [wrongOwner, back], [other, back], [front, back, front], [moved, back], [front],
      [animating, back],
    ] {
      for ordered in [true, false] {
        #expect(throws: ShotError.windowChanged) {
          _ = try WindowShotCapture.indices(for: selected, in: actual, ordered: ordered)
        }
      }
    }
    #expect(throws: ShotError.windowChanged) {
      _ = try WindowShotCapture.indices(for: selected, in: [back, front], ordered: true)
    }
    #expect(throws: ShotError.invalid) {
      _ = try WindowShotCapture.indices(for: [], in: selected, ordered: false)
    }
  }

  @Test func checkCompleteDisplaySetAndScale() throws {
    let first = displays[0]
    let changed = ShotDisplay(id: first.id, frame: first.frame, quartz: first.quartz, scale: 2)
    try WindowShotCapture.checkDisplays(displays, current: Array(displays.reversed()))
    for actual in [[first], [first, first], [changed, displays[1]], displays + [changed]] {
      #expect(throws: ShotError.changed) {
        try WindowShotCapture.checkDisplays(displays, current: actual)
      }
    }
  }

  @Test func nativeShadowAndTransparentTileSettings() throws {
    let tile = try #require(try plan().tiles.first)
    for shadow in [true, false] {
      let config = WindowShotCapture.configuration(tile, shadow: shadow)
      #expect(config.sourceRect == tile.source)
      #expect(config.width == tile.width && config.height == tile.height)
      #expect(config.ignoreShadowsDisplay == !shadow)
      #expect(!config.shouldBeOpaque && config.backgroundColor.alpha == 0)
      #expect(!config.includeChildWindows && !config.showsCursor && !config.showMouseClicks)
    }
  }

  @Test func checksBeforeFirstFrameBetweenFramesAndAfterComposition() async throws {
    let plan = try plan()
    var events = [String]()
    let image = try await WindowShotCapture.execute(plan, check: { events.append("check") }) {
      tile in
      events.append(tile.windows.map { String($0.number) }.joined(separator: ","))
      return try frame(tile)
    }
    #expect(events == ["check", "7,8", "check", "8", "check", "check"])
    #expect(image.width == plan.width && image.height == plan.height)
    for failure in 1...4 {
      var checks = 0
      var frames = 0
      await #expect(throws: ShotError.windowChanged) {
        _ = try await WindowShotCapture.execute(
          plan,
          check: {
            checks += 1
            if checks == failure { throw ShotError.windowChanged }
          }
        ) { tile in
          frames += 1
          return try frame(tile)
        }
      }
      #expect(frames == min(failure - 1, 2))
    }
  }

  @Test func rejectsMissingAndIncorrectFramesWithoutReturningPartialImage() async throws {
    let plan = try plan()
    for absent in [true, false] {
      var count = 0
      await #expect(throws: ShotError.changed) {
        _ = try await WindowShotCapture.execute(plan, check: {}) { tile in
          count += 1
          if count == 1 { return try frame(tile) }
          return absent ? nil : try frame(tile, extra: 1)
        }
      }
      #expect(count == 2)
    }
  }

  @Test func cancelledCaptureDoesNotReadNextDisplay() async throws {
    let plan = try plan()
    let task = Task { @MainActor in
      var count = 0
      do {
        _ = try await WindowShotCapture.execute(plan, check: {}) { tile in
          count += 1
          withUnsafeCurrentTask { $0?.cancel() }
          return try frame(tile)
        }
        Issue.record("取消后仍返回了截图")
      } catch is CancellationError {}
      return count
    }
    let count = try await task.value
    #expect(count == 1)
  }
}
