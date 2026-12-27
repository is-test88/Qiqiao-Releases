import AppKit
import ScreenCaptureKit

extension Desktop {
  // Only read geometry while the floating strip is visible. Ordinary catalog
  // scans (including background menu-bar recovery) don't need it.
  func menuFrames(_ rows: [Target]) -> [UUID: CGRect] {
    var frames: [UUID: CGRect] = [:]
    for row in rows where !row.appOnly {
      guard !Task.isCancelled else { break }
      if let frame = menuFrame(row.id) { frames[row.id] = frame }
    }
    return frames
  }
}

enum BarGlyphs {
  static func matches(_ item: CGRect, _ frame: CGRect, layer: Int) -> Bool {
    // Status items can include a point or two of padding on either side.
    guard [CGWindowLevelForKey(.statusWindow), CGWindowLevelForKey(.mainMenuWindow)].contains(Int32(layer)),
      frame.width >= 8, frame.width <= 180, frame.height >= 12, frame.height <= 60,
      !item.isEmpty, !item.isInfinite else { return false }
    return abs(item.midX - frame.midX) <= 2 && abs(item.midY - frame.midY) <= 2
      && abs(item.width - frame.width) <= 6 && abs(item.height - frame.height) <= 4
  }

  @concurrent static func load(_ rows: [Target], desktop: Desktop) async -> [UUID: CGImage] {
    guard !AppEnvironment.sandboxed, !rows.isEmpty, AXIsProcessTrusted(),
      CGPreflightScreenCaptureAccess() else { return [:] }
    let frames = await desktop.menuFrames(rows)
    guard !frames.isEmpty, !Task.isCancelled,
      let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    else { return [:] }
    var images: [UUID: CGImage] = [:]
    for row in rows {
      guard !Task.isCancelled, images.count < 64 else { break }
      guard let item = frames[row.id], let launch = row.launched,
        NSRunningApplication(processIdentifier: row.pid)?.processStartDate == launch else { continue }
      let windows = content.windows.filter { window in
        window.isOnScreen && window.owningApplication?.processID == row.pid
          && window.owningApplication?.bundleIdentifier == row.bundle
          && matches(item, window.frame, layer: Int(window.windowLayer))
      }
      guard windows.count == 1, let window = windows.first else { continue }
      let size = window.frame.size
      guard let bitmap = try? await WindowSurface.capture(window, size: CGSize(width: size.width * 2, height: size.height * 2)),
        !Task.isCancelled, CGPreflightScreenCaptureAccess(), AXIsProcessTrusted(),
        await desktop.menuFrame(row.id) == item else { continue }
      images[row.id] = bitmap
    }
    return images
  }
}

// Display only. Never cache a target or associate different menu extras by index.
@MainActor final class BarGlyphCache {
  private var images: [BarRecovery.Owner: CGImage] = [:]
  private var expiry: Task<Void, Never>?

  func clear() {
    expiry?.cancel()
    expiry = nil
    images.removeAll()
  }

  func replace(_ rows: [Target], images fresh: [UUID: CGImage]) {
    clear()
    var remaining = 512 * 1024
    let counts = Dictionary(grouping: rows, by: BarRecovery.Owner.init)
    for row in rows {
      let owner = BarRecovery.Owner(row)
      guard row.pid > 0, row.launched != nil, !row.bundle.isEmpty, !row.appOnly,
        counts[owner]?.count == 1, let image = fresh[row.id] else { continue }
      let cost = image.bytesPerRow * image.height
      guard cost <= remaining else { continue }
      remaining -= cost
      images[owner] = image
    }
    guard !images.isEmpty else { return }
    expiry = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(60)) } catch { return }
      self?.clear()
    }
  }

  func preview(_ rows: [Target]) -> [UUID: CGImage] {
    var result: [UUID: CGImage] = [:]
    for (owner, group) in Dictionary(grouping: rows, by: BarRecovery.Owner.init) {
      if group.count == 1, let row = group.first { result[row.id] = images[owner] }
    }
    return result
  }
}

extension BarRecovery.Owner {
  @MainActor var runningApplication: NSRunningApplication? {
    guard pid > 0, let launched, !bundle.isEmpty,
      let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
      app.bundleIdentifier == bundle, app.processStartDate == launched else { return nil }
    return app
  }

  // Launch Services can supply the running app before supplying its icon.
  // Only use the bundle of this process incarnation, never a name or a
  // lookup by bundle identifier that could return a different installation.
  @MainActor func icon(primary: (NSRunningApplication) -> NSImage? = { $0.icon }) -> NSImage? {
    guard let app = runningApplication else { return nil }
    if let image = primary(app) { return image }
    guard let url = app.bundleURL, url.isFileURL, url.pathExtension == "app" else { return nil }
    return NSWorkspace.shared.icon(forFile: url.path)
  }
}

// Grouping is per application. Resolve the app icon on the first draw, independently
// of screen capture and AX. Only the interactive strip needs live status images.
@MainActor final class BarGroupIcons {
  private var icons: [BarRecovery.Owner: NSImage] = [:]

  func icon(for row: Target) -> NSImage? {
    let owner = BarRecovery.Owner(row)
    if let icon = icons[owner] { return icon }
    guard let source = owner.icon() else { return nil }
    let size = NSSize(width: 20, height: 20)
    let proposed = NSRect(origin: .zero, size: size)
    var rect = proposed
    guard let bitmap = source.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
    let icon = NSImage(cgImage: bitmap, size: size)
    if icons.count >= 64 { icons.removeAll(keepingCapacity: true) }
    icons[owner] = icon
    return icon
  }
}
