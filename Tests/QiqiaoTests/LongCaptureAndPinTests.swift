import AppKit
import CoreGraphics
import Testing
@testable import Qiqiao

private func makePinPNG(_ color: NSColor) -> Data {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 80, pixelsHigh: 60,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  color.setFill()
  NSRect(x: 0, y: 0, width: 80, height: 60).fill()
  NSGraphicsContext.restoreGraphicsState()
  return rep.representation(using: .png, properties: [:])!
}

/// Renders a synthetic numbered page viewport at offset `scrollY` with fixed header/footer bars
/// and unique row content (including periodic repeated chat messages) across 30,000px.
private func renderNumberedViewport(
  scrollY: Int, width: Int = 360, height: Int = 600, header: Int = 44, footer: Int = 40
) -> CGImage {
  let space = CGColorSpace(name: CGColorSpace.sRGB)!
  let ctx = CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8,
    bytesPerRow: width * 4, space: space,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

  ctx.setFillColor(red: 0.98, green: 0.98, blue: 0.99, alpha: 1)
  ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

  // Scrollable unique numbered rows (each 48px tall) with rich horizontal texture
  let rowHeight = 48
  let contentStart = max(0, (scrollY - header) / rowHeight - 1)
  let contentEnd = (scrollY + height) / rowHeight + 2
  for row in contentStart...contentEnd {
    let docY = row * rowHeight
    let screenTopY = docY - scrollY
    let cgY = height - screenTopY - rowHeight
    if cgY + rowHeight <= footer || cgY >= height - header { continue }

    // Divider line
    ctx.setFillColor(red: 0.88, green: 0.89, blue: 0.92, alpha: 1)
    ctx.fill(CGRect(x: 12, y: cgY, width: width - 24, height: 1))

    // Every 25th row simulates a repeated short message ("收到"), while surrounding rows stay unique
    let repeated = row > 0 && row % 25 == 0
    let seed: UInt64 = repeated ? 0xCAFE_BABE : (UInt64(row &+ 1) &* 6364136223846793005 &+ 1442695040888963407)
    for col in 0..<8 {
      let bits = (seed >> (col * 7)) & 0x7f
      let r = CGFloat((bits & 0x1f)) / 31.0 * 0.65 + 0.15
      let g = CGFloat(((bits >> 2) & 0x1f)) / 31.0 * 0.65 + 0.15
      let b = CGFloat(((bits >> 4) & 0x1f)) / 31.0 * 0.65 + 0.15
      ctx.setFillColor(red: r, green: g, blue: b, alpha: 1)
      let bx = 18 + col * 40 + Int(bits % 8)
      let bw = 14 + Int(bits % 18)
      let bh = 10 + Int((bits >> 3) % 20)
      ctx.fill(CGRect(x: bx, y: cgY + 8 + Int(bits % 10), width: bw, height: bh))
    }
  }

  // Fixed top header bar (always stationary at top)
  ctx.setFillColor(red: 0.14, green: 0.18, blue: 0.24, alpha: 1)
  ctx.fill(CGRect(x: 0, y: height - header, width: width, height: header))

  // Fixed bottom footer bar (always stationary at bottom)
  ctx.setFillColor(red: 0.18, green: 0.20, blue: 0.25, alpha: 1)
  ctx.fill(CGRect(x: 0, y: 0, width: width, height: footer))

  return ctx.makeImage()!
}

@Test func longCaptureStitches30000PixelsWithFixedBarsAndReversalsWithoutDuplication() throws {
  let width = 360
  let height = 600
  let targetScroll = 29_400 // total rendered height = 29_400 + 600 = 30_000 px
  var canvas = ScrollCanvas(pixelBudget: 60_000_000)

  var y = 0
  let step = 180
  _ = try canvas.append(renderNumberedViewport(scrollY: y, width: width, height: height))

  var reversedOnce = false
  while y < targetScroll {
    // Perform a sudden stop + upward reversal midway to verify bidirectional continuity
    if !reversedOnce && y >= 14_400 {
      reversedOnce = true
      for back in [y - 120, y - 240, y - 120, y] {
        _ = try canvas.append(renderNumberedViewport(scrollY: back, width: width, height: height))
      }
      // Height must not grow or duplicate during an interior rewind
      #expect(canvas.height == y + height)
    }
    y = min(targetScroll, y + step)
    _ = try canvas.append(renderNumberedViewport(scrollY: y, width: width, height: height))
  }

  #expect(canvas.height == 30_000)
  let stitched = try canvas.rendered(preview: false)
  #expect(stitched.width == width)
  #expect(stitched.height == 30_000)
}

@MainActor
@Test func wheelLongCaptureBypassTemporarilyDisablesSmoothingAndRestoresOriginalSetting() {
  let wheel = Wheel()
  let originalSmoothY = wheel.smoothY
  let originalSmoothX = wheel.smoothX
  wheel.smoothY = true
  wheel.smoothX = true
  defer {
    wheel.setLongCaptureBypass(false)
    wheel.smoothY = originalSmoothY
    wheel.smoothX = originalSmoothX
  }

  #expect(!wheel.longCaptureBypass)
  wheel.setLongCaptureBypass(true)
  #expect(wheel.longCaptureBypass)
  // Persistent user smoothing settings remain intact while bypassed
  #expect(wheel.profile.smoothY)
  #expect(wheel.profile.smoothX)

  wheel.setLongCaptureBypass(false)
  #expect(!wheel.longCaptureBypass)
  #expect(wheel.profile.smoothY)
  #expect(wheel.profile.smoothX)
}

@MainActor
@Test func pinBoardClickThroughBatchHideRestoreAndOptionalLaunchPersistence() async throws {
  let suiteName = "qiqiao.test.pins.\(UUID().uuidString)"
  let defaults = UserDefaults(suiteName: suiteName)!
  let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent("qiqiao-r3b-pins-\(UUID().uuidString)", isDirectory: true)
  defer {
    defaults.removePersistentDomain(forName: suiteName)
    try? FileManager.default.removeItem(at: dir)
  }

  let board = PinBoard(defaults: defaults, storageDirectory: dir)
  #expect(!board.restoreOnLaunch)

  let img1 = try await PinImage.make(makePinPNG(.systemRed))
  let img2 = try await PinImage.make(makePinPNG(.systemBlue))

  #expect(board.show(img1, clickThrough: true))
  #expect(board.show(img2, clickThrough: false))
  #expect(board.count == 2)
  #expect(board.clickThroughCount == 1)
  // Disabled by default -> no persisted directory
  #expect(!FileManager.default.fileExists(atPath: dir.path))

  // Recover click-through pins via menu command
  board.restoreClickThroughAll()
  #expect(board.clickThroughCount == 0)

  // Batch hide & restore
  board.hideAll()
  #expect(board.hiddenAll)
  #expect(board.count == 2)
  board.showAll()
  #expect(!board.hiddenAll)
  #expect(board.count == 2)

  // Opt-in restart persistence
  board.restoreOnLaunch = true
  #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("manifest.json").path))

  board.shutdown()
  #expect(board.count == 0)
  // Simulate relaunch in a new PinBoard instance pointing to the same defaults & directory
  let relaunched = PinBoard(defaults: defaults, storageDirectory: dir)
  #expect(relaunched.restoreOnLaunch)
  await relaunched.restoreSavedPins()
  #expect(relaunched.count == 2)

  relaunched.closeAll()
  let empty = PinBoard(defaults: defaults, storageDirectory: dir)
  await empty.restoreSavedPins()
  #expect(empty.count == 0)

  // Turning off restoreOnLaunch immediately clears persisted recovery data
  relaunched.restoreOnLaunch = false
  #expect(!FileManager.default.fileExists(atPath: dir.path))

  board.closeAll()
  relaunched.closeAll()
}
