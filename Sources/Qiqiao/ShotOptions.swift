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

  init(_ rect: CGRect, on display: ShotDisplay) throws {
    self.display = display
    geometry = try ShotGeometry(selection: rect, display: display.frame.size, scale: display.scale)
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
    return parts.joined(separator: " · ")
  }
}

struct ShotOptionsMenu: View {
  @Bindable var model: Model
  var body: some View {
    Menu {
      Text("本次运行有效 · 只影响截图")
      Picker("选区尺寸（像素）", selection: $model.shotOptions.preset) {
        ForEach(ShotOptions.Preset.allCases, id: \.self) { Text($0.rawValue) }
      }
      Picker("截图延时", selection: $model.shotOptions.delay) {
        ForEach([0, 3, 5, 10], id: \.self) { n in Text(n == 0 ? "立即截图" : "\(n) 秒") }
      }
      Toggle("自动识别指针下的窗口", isOn: $model.shotOptions.snap)
      Toggle("选区添加透明阴影", isOn: $model.shotOptions.shadow)
      Toggle("窗口截图保留阴影", isOn: $model.shotOptions.windowShadow)
      Divider()
      Button("恢复默认选项") { model.shotOptions = ShotOptions() }
      if model.lastShot != nil {
        Button("忘记上次区域") { model.lastShot = nil }
      }
    } label: {
      Label("截图选项", systemImage: "slider.horizontal.3")
    }.clayMenu().fixedSize().panelHint("区域截图、主屏幕和窗口截图 · 不影响长截图和识别")
  }
}
