import SwiftUI

struct ShotDisplay: Equatable {
  let id: CGDirectDisplayID
  let frame: CGRect
  let quartz: CGRect
  let scale: CGFloat

  @MainActor static func read(_ screen: NSScreen) -> Self? {
    guard let id = screen.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID else {
      return nil
    }
    return Self(
      id: id, frame: screen.frame, quartz: CGDisplayBounds(id), scale: screen.backingScaleFactor)
  }

  @MainActor var current: Bool {
    !PreviewDisplays.pausedNow && NSScreen.screens.contains { Self.read($0) == self }
  }

  func candidates(_ windows: [WindowSurface]) -> [CGRect] {
    windows.compactMap(candidate)
  }

  func candidate(_ window: WindowSurface) -> CGRect? {
    guard frame.size == quartz.size else { return nil }
    let intersection = window.bounds.intersection(quartz)
    guard !intersection.isNull, intersection.width >= 16, intersection.height >= 16 else {
      return nil
    }
    return CGRect(
      x: intersection.minX - quartz.minX, y: quartz.maxY - intersection.maxY,
      width: intersection.width, height: intersection.height)
  }
}

struct ShotArea: Equatable {
  let display: ShotDisplay
  let rect: CGRect
  let geometry: ShotGeometry
  let pixelScale: CGFloat

  init(_ rect: CGRect, on display: ShotDisplay, pixelScale: CGFloat? = nil) throws {
    self.display = display
    self.pixelScale = pixelScale ?? display.scale
    // A window spanning mixed-density displays is captured at its maximum
    // backing scale. Keep edits on that pixel grid through the final crop.
    geometry = try ShotGeometry(selection: rect, display: display.frame.size, scale: self.pixelScale)
    self.rect = CGRect(
      x: geometry.source.minX, y: display.frame.height - geometry.source.maxY,
      width: geometry.source.width, height: geometry.source.height)
  }

  func previous(on screen: ShotDisplay) -> CGRect? { screen == display ? rect : nil }
}

struct ShotOptions {
  enum Preset: String, CaseIterable {
    case free = "自由选择"
    case square = "512 × 512"
    case hd = "1280 × 720"
    case fullHD = "1920 × 1080"
    var pixels: CGSize? {
      switch self {
      case .free: nil
      case .square: CGSize(width: 512, height: 512)
      case .hd: CGSize(width: 1280, height: 720)
      case .fullHD: CGSize(width: 1920, height: 1080)
      }
    }
  }
  var preset = Preset.free
  var delay = 0
  var snap = true
  var shadow = false
  var windowShadow = false

  var summary: String {
    var parts = [preset.rawValue]
    if delay > 0 { parts.append("延时 \(delay) 秒") }
    if shadow { parts.append("选区阴影") }
    if windowShadow { parts.append("窗口阴影") }
    return parts.joined(separator: "，")
  }
}
