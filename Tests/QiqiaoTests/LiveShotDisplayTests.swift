import AppKit
import ScreenCaptureKit
import Testing

@testable import Qiqiao

// Opt-in only. Supply the CG display number of an empty, disposable 1×
// secondary screen. No image or clipboard content is written outside the test.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["QIQIAO_SHOT_SCREEN_ID"] != nil))
func liveShotMixedDisplaysAndCounterExclusion() async throws {
  _ = NSApplication.shared
  let lowID = try #require(CGDirectDisplayID(ProcessInfo.processInfo.environment["QIQIAO_SHOT_SCREEN_ID"] ?? ""))
  try #require(CGPreflightScreenCaptureAccess() && CGDisplayIsMain(lowID) == 0 && CGDisplayIsBuiltin(lowID) == 0)
  let screens = NSScreen.screens.compactMap { ShotDisplay.read($0) }
  let low = try #require(screens.first { $0.id == lowID && $0.scale == 1 })
  let high = try #require(screens.first { $0.id != lowID && $0.scale == 2 })
  func sample(_ display: ShotDisplay, _ color: NSColor) -> NSPanel {
    let area = CGRect(x: display.frame.midX - 180, y: display.frame.midY - 110, width: 360, height: 220)
    let panel = NSPanel(contentRect: area, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
    panel.animationBehavior = .none
    panel.hasShadow = false
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.ignoresMouseEvents = true
    panel.backgroundColor = color
    // Only the dedicated secondary fixture needs to be in front, and only
    // during the display-region comparison below. Window capture can stay behind.
    panel.orderBack(nil)
    panel.display()
    return panel
  }
  let red = sample(low, NSColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1))
  let blue = sample(high, NSColor(srgbRed: 0.05, green: 0.15, blue: 0.95, alpha: 1))
  defer { red.close(); blue.close() }
  try await Task.sleep(for: .milliseconds(500))
  func surface(_ panel: NSPanel) throws -> WindowSurface {
    try #require(WindowSurface.visible(owners: [getpid()]).first { $0.number == CGWindowID(panel.windowNumber) })
  }
  func native(_ panel: NSPanel, _ display: ShotDisplay) async throws -> CGImage {
    let target = try surface(panel)
    let capture = try await SelectionStill.capture(on: display, target: target, displays: screens,
      shadow: false, excluding: kCGNullWindowID)
    try #require(display.quartz.contains(target.bounds) && capture.scale == display.scale)
    let image = capture.image
    try #require(image.width == Int(360 * display.scale) && image.height == Int(220 * display.scale))
    return image
  }
  func rgb(_ image: CGImage, rect: CGRect) throws -> [UInt8] {
    let c = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let source = try #require(image.cropping(to: rect))
    c.draw(source, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return Array(UnsafeBufferPointer(start: c.data?.assumingMemoryBound(to: UInt8.self), count: 4))
  }
  let small = try await native(red, low), large = try await native(blue, high)
  let pixel = CGRect(x: 90, y: 80, width: 10, height: 10)
  try #require(try rgb(small, rect: pixel)[0] > 200 && rgb(large, rect: pixel)[2] > 200)
  print("DISPLAY native=360x220@1,720x440@2")

  // Use the compositor's real order, not the order of fixture creation.
  let ids = [red, blue].map { CGWindowID($0.windowNumber) }
  let windows = WindowSurface.visible(owners: [getpid()]).filter { ids.contains($0.number) }
  try #require(windows.count == 2)
  let plan = try WindowShotPlan(windows: windows, displays: screens, shadow: false)
  let composite = try await WindowShotCapture.take(windows: windows, displays: screens, shadow: false)
  try #require(composite.width == plan.width && composite.height == plan.height && plan.tiles.count == 2)
  for tile in plan.tiles {
    let frame = tile.destination
    let box = CGRect(x: frame.midX - 3, y: CGFloat(composite.height) - frame.midY - 3, width: 6, height: 6)
    let channels = try rgb(composite, rect: box)
    try #require(channels[tile.display.id == lowID ? 0 : 2] > 200 && channels[3] == 255)
  }
  print("DISPLAY composed=\(plan.width)x\(plan.height) tiles=2 colors=matched")
  blue.orderOut(nil)

  // Inspect only the controlled red rectangle on the temporary screen.
  // A normal-level window (e.g. Finder during the drop test) can cover the
  // sample after the window-only test. Prove the background before comparing.
  red.level = .floating
  red.orderFrontRegardless()
  try await Task.sleep(for: .milliseconds(200))
  let frame = red.frame
  let area = try ShotArea(CGRect(x: frame.midX - low.frame.minX - 90, y: frame.midY - low.frame.minY - 28,
                                 width: 180, height: 56), on: low)
  func region() async throws -> Data {
    try #require(low.current && low.id != CGMainDisplayID() && red.screen?.backingScaleFactor == 1)
    let screen = try await SelectionStill.capture(on: low, target: nil, displays: screens, shadow: false,
                                                 excluding: kCGNullWindowID)
    let crop = try screen.crop(area)
    for x in [0, 89, 179] {
      for y in [0, 27, 55] {
        let value = try rgb(crop, rect: CGRect(x: x, y: y, width: 1, height: 1))
        try #require(value[0] > 200 && value[1] < 64 && value[2] < 64 && value[3] == 255)
      }
    }
    return try await Flatten.png(crop, marks: [])
  }
  let before = try await region()
  let model = Model()
  let batch = ShotBatch(model)
  model.shotBatch = batch
  defer { batch.shutdown(discard: true) }
  try await batch.receive(Flatten.png(small, marks: []), ticket: batch.begin())
  batch.showCounter()
  let badge = try #require(batch.windows.panel)
  badge.setFrameOrigin(CGPoint(x: frame.midX - badge.frame.width / 2, y: frame.midY - badge.frame.height / 2))
  try await Task.sleep(for: .milliseconds(350))
  // A floating HUD is not a layer-zero window candidate. Capture that exact
  // overlay alone as a positive control before checking the display exclusion.
  let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
  let visible = try #require(content.windows.first { $0.windowID == CGWindowID(badge.windowNumber)
    && $0.owningApplication?.processID == getpid() })
  try #require(low.quartz.contains(visible.frame) && visible.frame.contains(CGPoint(
    x: area.geometry.source.midX + low.quartz.minX, y: area.geometry.source.midY + low.quartz.minY)) && badge.isVisible)
  let config = SCStreamConfiguration()
  config.width = Int(visible.frame.width)
  config.height = Int(visible.frame.height)
  config.ignoreShadowsSingleWindow = true
  config.showsCursor = false
  let badgePixels = try await SCScreenshotManager.captureImage(
      contentFilter: SCContentFilter(desktopIndependentWindow: visible), configuration: config)
  try #require(try rgb(badgePixels, rect: CGRect(x: 30, y: 15, width: 8, height: 8))[3] > 100)
  let after = try await region()
  #expect(before == after)
  batch.windows.hideAll()
  print("DISPLAY counter=visible suppressed=\(before == after) checked=180x56")

  red.level = .normal
  red.setFrameOrigin(CGPoint(x: high.frame.midX - 180, y: high.frame.midY - 110))
  try await Task.sleep(for: .milliseconds(350))
  let moved = try await native(red, high)
  #expect(try rgb(moved, rect: pixel)[0] > 200)
  print("DISPLAY moved=1-to-2 previous-area-reused=\(area.previous(on: high) != nil)")
  #expect(area.previous(on: high) == nil)
}
