import AppKit
@preconcurrency import ScreenCaptureKit

@MainActor enum WindowShotCapture {
  // A sleep/wake or Space round trip can leave identical snapshots at both ends.
  private final class Observation: NSObject {
    private(set) var interrupted = false

    override init() {
      super.init()
      NotificationCenter.default.addObserver(
        self, selector: #selector(interrupt),
        name: NSApplication.didChangeScreenParametersNotification,
        object: nil)
      for name in [
        NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
        NSWorkspace.sessionDidResignActiveNotification,
        NSWorkspace.activeSpaceDidChangeNotification,
      ] {
        NSWorkspace.shared.notificationCenter.addObserver(
          self, selector: #selector(interrupt), name: name, object: nil)
      }
    }

    @objc private func interrupt() { interrupted = true }

    func stop() {
      NotificationCenter.default.removeObserver(self)
      NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
  }

  // Quartz supplies stacking order. ScreenCaptureKit supplies objects to include,
  // whose enumeration order must not be used as a substitute for Quartz order.
  static func indices(
    for selected: [WindowSurface], in candidates: [WindowSurface], ordered: Bool
  ) throws -> [Int] {
    let ids = Set(selected.map(\.number))
    guard !ids.isEmpty, ids.count == selected.count, !ids.contains(kCGNullWindowID),
      selected.allSatisfy({ $0.pid > 0 && !$0.bounds.isEmpty })
    else { throw ShotError.invalid }
    var lookup = [CGWindowID: Int]()
    for i in candidates.indices where ids.contains(candidates[i].number) {
      guard lookup.updateValue(i, forKey: candidates[i].number) == nil else {
        throw ShotError.windowChanged
      }
    }
    var previous = -1
    return try selected.map { window in
      guard let i = lookup[window.number], candidates[i] == window, !ordered || i > previous else {
        throw ShotError.windowChanged
      }
      previous = i
      return i
    }
  }

  static func checkDisplays(_ expected: [ShotDisplay], current: [ShotDisplay]) throws {
    guard !expected.isEmpty, Set(expected.map(\.id)).count == expected.count,
      expected.sorted(by: { $0.id < $1.id }) == current.sorted(by: { $0.id < $1.id })
    else { throw ShotError.changed }
  }

  private static func surface(_ window: SCWindow) -> WindowSurface {
    // Preserve every ID for duplicate detection, including unusable candidates.
    let owner = window.isOnScreen && window.windowLayer == 0 ? window.owningApplication : nil
    return WindowSurface(number: window.windowID, pid: owner?.processID ?? 0, bounds: window.frame)
  }

  static func configuration(_ tile: WindowShotPlan.Tile, shadow: Bool) -> SCStreamConfiguration {
    let config = SCStreamConfiguration()
    config.pixelFormat = kCVPixelFormatType_32BGRA
    config.width = tile.width
    config.height = tile.height
    config.sourceRect = tile.source
    config.backgroundColor = .clear
    config.shouldBeOpaque = false
    config.includeChildWindows = false
    config.showsCursor = false
    config.showMouseClicks = false
    config.ignoreShadowsDisplay = !shadow
    return config
  }

  static func take(windows: [WindowSurface], displays: [ShotDisplay], shadow: Bool,
                   limitTo display: ShotDisplay? = nil,
                   preview: (([WindowShotPlan.Segment]) -> Void)? = nil) async throws
    -> CGImage
  {
    try Task.checkCancellation()
    if let display, !displays.contains(display) { throw ShotError.changed }
    let plan = try WindowShotPlan(windows: windows, displays: display.map { [$0] } ?? displays, shadow: shadow)
    let owners = Set(windows.map(\.pid))
    let observation = Observation()
    defer { observation.stop() }
    func check() throws {
      try Task.checkCancellation()
      guard !observation.interrupted, PasteTarget.sessionActive,
        let app = NSWorkspace.shared.frontmostApplication,
        app.bundleIdentifier != "com.apple.loginwindow", CGPreflightScreenCaptureAccess()
      else { throw ShotError.windowChanged }
      let screens = NSScreen.screens
      let current = screens.compactMap { ShotDisplay.read($0) }
      guard screens.count == current.count,
        current.allSatisfy({ CGDisplayIsActive($0.id) != 0 && CGDisplayIsAsleep($0.id) == 0 })
      else { throw ShotError.changed }
      try checkDisplays(displays, current: current)
      _ = try indices(for: windows, in: WindowSurface.visible(owners: owners), ordered: true)
    }

    try check()
    let content = try await SCShareableContent.excludingDesktopWindows(
      true, onScreenWindowsOnly: true)
    try Task.checkCancellation()
    let candidates = content.windows
    let surfaces = candidates.map { surface($0) }
    _ = try indices(for: windows, in: surfaces, ordered: false)
    return try await execute(plan, check: check, preview: preview) { tile in
      let matches = content.displays.filter { $0.displayID == tile.display.id }
      guard matches.count == 1, let display = matches.first, display.frame == tile.display.quartz
      else { throw ShotError.changed }
      let included = try indices(for: tile.windows, in: surfaces, ordered: false).map {
        candidates[$0]
      }
      let filter = SCContentFilter(display: display, including: included)
      filter.includeMenuBar = false
      if #available(macOS 15.2, *) {
        let filtered = filter.includedWindows.map { surface($0) }
        guard filtered.count == included.count else { throw ShotError.windowChanged }
        _ = try indices(for: tile.windows, in: filtered, ordered: false)
      }
      try Task.checkCancellation()
      return try await SCScreenshotManager.captureImage(
        contentFilter: filter, configuration: configuration(tile, shadow: shadow))
    }
  }

  static func execute(
    _ plan: WindowShotPlan, check: () throws -> Void,
    preview: (([WindowShotPlan.Segment]) -> Void)? = nil,
    capture: (WindowShotPlan.Tile) async throws -> CGImage?
  ) async throws -> CGImage {
    func validate() throws {
      try Task.checkCancellation()
      try check()
    }
    try validate()
    var images = [CGImage]()
    for tile in plan.tiles {
      let frame = try await capture(tile)
      try validate()
      guard let frame, frame.width == tile.width, frame.height == tile.height else {
        throw ShotError.changed
      }
      images.append(frame)
    }
    let image = try await plan.compose(images)
    try validate()
    // Publish only after all display, window and session checks have passed.
    if images.count > 1 {
      preview?(zip(images, plan.tiles).map { WindowShotPlan.Segment(image: $0, destination: $1.destination) })
    }
    return image
  }
}
