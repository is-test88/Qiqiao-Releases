import CoreGraphics
import Foundation
import ScreenCaptureKit

// Geometry is not evidence that we can raise, close or control this window.
struct WindowSurface: Equatable, Sendable {
  let number: CGWindowID
  let pid: pid_t
  let bounds: CGRect

  static func onScreenRows() -> [[String: Any]] {
    CGWindowListCopyWindowInfo(
      [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  }

  static func visible(owners: Set<pid_t>, snapshot: [[String: Any]]? = nil) -> [WindowSurface] {
    guard !owners.isEmpty else { return [] }
    return (snapshot ?? onScreenRows()).compactMap { row in
      guard let pid = row[kCGWindowOwnerPID as String] as? pid_t, owners.contains(pid),
        let number = row[kCGWindowNumber as String] as? CGWindowID, number != kCGNullWindowID,
        row[kCGWindowLayer as String] as? Int == 0,
        let rect = row[kCGWindowBounds as String] as? NSDictionary,
        let bounds = CGRect(dictionaryRepresentation: rect), bounds.width >= 1, bounds.height >= 1,
        !bounds.isInfinite, !bounds.isNull
      else { return nil }
      return WindowSurface(
        number: number, pid: pid, bounds: bounds)
    }
  }
}

struct WindowIdentity: Equatable, Sendable {
  let pid: pid_t
  let title: String
  let frame: CGRect
  func matches(_ candidate: WindowIdentity, bundle: String = "") -> Bool {
    // Chrome decorates the AX title, while ScreenCaptureKit returns the tab title.
    let decorated = bundle == "com.google.Chrome" && !candidate.title.isEmpty
      && title == candidate.title + " - Google Chrome"
    guard pid == candidate.pid, !title.isEmpty, title == candidate.title || decorated, !frame.isEmpty else {
      return false
    }
    let other = candidate.frame
    return abs(frame.minX - other.minX) <= 1 && abs(frame.minY - other.minY) <= 1
      && abs(frame.width - other.width) <= 1 && abs(frame.height - other.height) <= 1
  }
  func previewIndex(in candidates: [WindowIdentity], bundle: String) throws -> Int {
    let indices = candidates.indices.filter { matches(candidates[$0], bundle: bundle) }
    guard let first = indices.first else { throw PreviewError.changed }
    guard indices.count == 1 else { throw PreviewError.ambiguous }
    return first
  }
  var previewSize: CGSize? { fitted(width: 520, height: 280) }
  var detailSize: CGSize? { fitted(width: 1440, height: 900) }
  private func fitted(width: CGFloat, height: CGFloat) -> CGSize? {
    guard frame.width.isFinite, frame.height.isFinite, frame.width >= 1, frame.height >= 1 else {
      return nil
    }
    let ratio = min(width / frame.width, height / frame.height, 2)
    return CGSize(
      width: max(1, floor(frame.width * ratio)), height: max(1, floor(frame.height * ratio)))
  }
}

enum PreviewDisplays {
  // Unknown state should not block a supported capture, including virtual displays.
  static func paused(_ states: [(active: Bool, asleep: Bool)]) -> Bool {
    !states.isEmpty && states.allSatisfy { !$0.active || $0.asleep }
  }

  static var pausedNow: Bool {
    var count: UInt32 = 0
    guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return false }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return false }
    return paused(
      ids.prefix(Int(count)).map {
        (CGDisplayIsActive($0) != 0, CGDisplayIsAsleep($0) != 0)
      })
  }
}

enum PreviewError: String, Error {
  case displayPaused = "没有正在显示画面的屏幕。请唤醒显示器并解锁后重试。"
  case permission = "系统未允许预览。请检查七巧的录屏权限后重试。"
  case changed = "暂时看不到这个窗口"
  case ambiguous = "有多个相同窗口，无法确定预览哪个"
  case captureFailed = "系统未能获取画面（-3811）。请确保屏幕已解锁、窗口可见后重试。"
  case unsupported = "当前版本缺少预览所需的系统授权声明。仍可直接打开应用。"
  case unavailable = "暂时无法获取预览。可重试，或刷新列表后重新选择。"

  static func classify(_ error: Error) -> Self {
    if let failure = error as? Self { return failure }
    let system = error as NSError
    guard system.domain == SCStreamErrorDomain else { return .unavailable }
    switch SCStreamError.Code(rawValue: system.code) {
    case .userDeclined: return .permission
    case .internalError: return .captureFailed
    case .missingEntitlements: return .unsupported
    case .noWindowList, .noDisplayList, .noCaptureSource: return .changed
    default: return .unavailable
    }
  }

  var canRetry: Bool {
    switch self {
    case .permission, .displayPaused, .captureFailed, .unavailable: true
    case .changed, .ambiguous, .unsupported: false
    }
  }
}

extension WindowSurface {
  func validate(_ surfaces: [Self]) throws {
    guard number != kCGNullWindowID, pid > 0, !bounds.isEmpty,
      surfaces.filter({ $0.number == number }) == [self]
    else { throw PreviewError.changed }
  }

  func selectedWindow(bundle: String) async throws -> SCWindow {
    try Task.checkCancellation()
    guard CGPreflightScreenCaptureAccess() else { throw PreviewError.permission }
    try validate(Self.visible(owners: [pid]))
    let content = try await SCShareableContent.excludingDesktopWindows(
      true, onScreenWindowsOnly: true)
    try Task.checkCancellation()
    let matching = content.windows.filter { $0.windowID == number }
    guard matching.count == 1, let window = matching.first,
      window.owningApplication?.processID == pid,
      window.owningApplication?.bundleIdentifier == bundle,
      window.isOnScreen, window.windowLayer == 0
    else {
      throw PreviewError.changed
    }
    try validate(Self.visible(owners: [pid]))
    return window
  }

  func thumbnail(bundle: String) async throws -> CGImage {
    let window = try await selectedWindow(bundle: bundle)
    guard let size = WindowIdentity(pid: pid, title: "", frame: window.frame).detailSize else {
      throw PreviewError.changed
    }
    let image = try await Self.capture(window, size: size)
    try Task.checkCancellation()
    guard CGPreflightScreenCaptureAccess() else { throw PreviewError.permission }
    try validate(Self.visible(owners: [pid]))
    return image
  }

  static func capture(_ window: SCWindow, size: CGSize) async throws -> CGImage {
    try Task.checkCancellation()
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let config = SCStreamConfiguration()
    config.width = Int(size.width)
    config.height = Int(size.height)
    config.ignoreShadowsSingleWindow = true
    config.showsCursor = false
    config.includeChildWindows = false
    return try await SCScreenshotManager.captureImage(
      contentFilter: filter, configuration: config)
  }
}
