import AppKit

/// The adjacent duration command opens the keyboard-accessible wake controls.
@MainActor final class WakeMenuTimes: NSView {
  static let options = [15, 30, 45, 60, 120, 240, 480, 0]
  static func label(_ minutes: Int) -> String {
    minutes == 0 ? "持续唤醒" : minutes < 60 ? "\(minutes) 分钟" : "\(minutes / 60) 小时"
  }
  private let stop: (() -> Void)?
  private let end: Date?
  private let select: (Int) -> Void

  init(current: Int? = nil, end: Date? = nil, stop: (() -> Void)? = nil, select: @escaping (Int) -> Void) {
    self.stop = stop
    self.end = end
    self.select = select
    super.init(frame: NSRect(x: 0, y: 0, width: 328, height: 112))
    for n in Self.options {
      let title = Self.label(n)
      let button = SunKey(title: title, target: self, action: #selector(choose(_:)))
      button.isBordered = false
      button.controlSize = .small
      button.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
      button.tag = n
      button.current = current == n
      button.setAccessibilitySelected(current == n)
      button.toolTip = n == 0 ? "持续到手动停止" : "唤醒至 " + Date().addingTimeInterval(Double(n * 60)).formatted(date: .omitted, time: .shortened)
      button.setAccessibilityLabel(Self.label(n))
      addSubview(button)
    }
    if stop != nil {
      let button = WakeStopKey(title: "停止唤醒", target: self, action: #selector(stopWake))
      button.isBordered = false
      button.frame = Self.landscape
      button.toolTip = "停止保持唤醒"
      button.setAccessibilityLabel("停止保持唤醒")
      addSubview(button)
    }
    needsLayout = true
  }

  private static let landscape = NSRect(x: 10, y: 6, width: 62, height: 100)

  @objc private func stopWake() {
    enclosingMenuItem?.menu?.cancelTracking()
    stop?()
  }

  override func layout() {
    super.layout()
    let width = (bounds.width - 88) / 4
    for (i, view) in subviews.compactMap({ $0 as? SunKey }).enumerated() {
      view.frame = NSRect(x: 78 + CGFloat(i % 4) * width, y: i < 4 ? 57 : 6, width: width - 2, height: 49).integral
    }
  }

  fileprivate var preview: Int? {
    didSet {
      needsDisplay = true
      subviews.last?.needsDisplay = true
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    let frame = Self.landscape
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSBezierPath(roundedRect: frame, xRadius: 12, yRadius: 12).addClip()
    let sky = NSColor(srgbRed: 1, green: 0.66, blue: 0.32, alpha: 1)
    let cream = NSColor(srgbRed: 1, green: 0.94, blue: 0.78, alpha: 1)
    NSGradient(starting: sky, ending: cream)?.draw(in: frame, angle: 90)
    for r: CGFloat in [28, 20, 12] {
      NSColor.white.withAlphaComponent(r == 12 ? 0.94 : 0.18).setFill()
      NSBezierPath(ovalIn: NSRect(x: 41-r, y: 51-r, width: 2*r, height: 2*r)).fill()
    }
    func ridge(_ points: [CGPoint], _ color: NSColor) {
      let path = NSBezierPath()
      path.move(to: points[0])
      for point in points.dropFirst() { path.line(to: point) }
      path.close()
      color.setFill()
      path.fill()
    }
    let peach = NSColor(srgbRed: 0.98, green: 0.53, blue: 0.27, alpha: 1)
    let ember = NSColor(srgbRed: 0.83, green: 0.29, blue: 0.14, alpha: 1)
    ridge([.init(x: 10, y: 55), .init(x: 50, y: 26), .init(x: 10, y: 26)], peach)
    ridge([.init(x: 72, y: 60), .init(x: 16, y: 22), .init(x: 72, y: 22)], ember)
    ridge([.init(x: 10, y: 44), .init(x: 72, y: 12), .init(x: 72, y: 6), .init(x: 10, y: 6)], peach)
    ridge([.init(x: 72, y: 33), .init(x: 10, y: 6), .init(x: 72, y: 6)], ember)
    let ink = NSColor(srgbRed: 0.34, green: 0.14, blue: 0.08, alpha: 1)
    let until = preview.map { Date().addingTimeInterval(Double($0 * 60)) } ?? end
    let ongoing = preview == 0 || (preview == nil && subviews.contains { ($0 as? SunKey)?.current == true } && end == nil)
    let clock = (until ?? Date()).formatted(.dateTime.hour(.twoDigits(amPM: .omitted))
      .minute(.twoDigits).locale(Locale(identifier: "zh_CN")))
    let caption = ongoing ? "持续唤醒" : until == nil ? clock : "至 " + clock
    if stop == nil || preview != nil {
      drawCentered(caption, at: CGPoint(x: 41, y: 90), size: until == nil && !ongoing ? 13 : 11, color: ink)
    }
    NSColor.labelColor.withAlphaComponent(0.12).setFill()
    NSRect(x: 82, y: 55.5, width: bounds.width - 100, height: 0.5).fill()
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  @objc private func choose(_ sender: NSButton) {
    enclosingMenuItem?.menu?.cancelTracking()
    select(sender.tag)
  }
}

private final class WakeStopKey: NSButton {
  override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

  override func draw(_ dirtyRect: NSRect) {
    guard (superview as? WakeMenuTimes)?.preview == nil else { return }
    let red = NSColor(srgbRed: 0.72, green: 0.17, blue: 0.06, alpha: 1)
    (isHighlighted ? red.blended(withFraction: 0.25, of: .black) ?? red : red).setFill()
    NSBezierPath(roundedRect: NSRect(x: 5, y: 6, width: 52, height: 23), xRadius: 11.5, yRadius: 11.5).fill()
    NSColor.white.setFill()
    NSBezierPath(roundedRect: NSRect(x: 12, y: 13, width: 9, height: 9), xRadius: 2, yRadius: 2).fill()
    drawCentered("停止", at: CGPoint(x: 37, y: 17.5), size: 12, color: .white)
  }
}

private final class SunKey: NSButton {
  private var hovering = false {
    didSet {
      needsDisplay = true
      guard let grid = superview as? WakeMenuTimes else { return }
      if hovering { grid.preview = tag } else if grid.preview == tag { grid.preview = nil }
    }
  }
  var current = false
  private var region: NSTrackingArea?

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let region { removeTrackingArea(region) }
    let area = NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    region = area
  }
  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { hovering = false }

  override func draw(_ dirtyRect: NSRect) {
    let hot = hovering || isHighlighted
    let tint = NSColor(srgbRed: 0.83, green: 0.28, blue: 0.06, alpha: 1)
    if current || hot {
      let tile = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
      (current ? tint : NSColor.labelColor.withAlphaComponent(0.09)).setFill()
      tile.fill()
    }
    let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let accent = dark ? NSColor(srgbRed: 1, green: 0.72, blue: 0.39, alpha: 1) : tint
    let value = tag == 0 ? "∞" : String(tag < 60 ? tag : tag / 60)
    let unit = tag == 0 ? "持续" : tag < 60 ? "分钟" : "小时"
    drawCentered(value, at: CGPoint(x: bounds.midX, y: 17), size: tag == 0 ? 24 : 19,
                 color: current ? .white : hot || tag == 0 ? accent : .labelColor)
    drawCentered(unit, at: CGPoint(x: bounds.midX, y: 36), size: 10.5,
                 color: current ? .white : .labelColor.withAlphaComponent(0.76))
  }
}

@MainActor private func drawCentered(_ text: String, at point: CGPoint, size: CGFloat, color: NSColor) {
  let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: size > 12 ? .semibold : .medium)
  let attributes: [NSAttributedString.Key: Any] = [.foregroundColor: color, .font: font]
  let extent = (text as NSString).size(withAttributes: attributes)
  (text as NSString).draw(at: CGPoint(x: point.x - extent.width / 2, y: point.y - extent.height / 2),
                          withAttributes: attributes)
}

private final class DisplayKey: NSButton {
  override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

  override func draw(_ dirtyRect: NSRect) {
    let selected = state == .on
    let ember = NSColor(srgbRed: 0.78, green: 0.25, blue: 0.04, alpha: 1)
    let ink: NSColor = selected ? .white : .labelColor
    let tile = NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10)
    (selected ? ember : NSColor.labelColor.withAlphaComponent(0.055)).setFill()
    tile.fill()
    if isHighlighted {
      NSColor.black.withAlphaComponent(0.12).setFill()
      tile.fill()
    }
    let center = bounds.midY
    func symbol(_ name: String, x: CGFloat) {
      let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        .applying(.init(paletteColors: [ink]))
      guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(config) else { return }
      image.draw(in: NSRect(x: x - image.size.width / 2, y: center - image.size.height / 2, width: image.size.width, height: image.size.height),
                 from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    symbol(tag == 0 ? "moon.fill" : "sun.max.fill", x: bounds.midX - 38)
    drawCentered(title, at: CGPoint(x: bounds.midX, y: center), size: 13, color: ink)
    if selected { symbol("checkmark", x: bounds.midX + 39) }
  }
}

@MainActor final class WakeDisplayChoice: NSView {
  private let apply: (Bool) -> Bool
  private let running: Bool

  init(lit: Bool, running: Bool, apply: @escaping (Bool) -> Bool) {
    self.apply = apply
    self.running = running
    super.init(frame: NSRect(x: 0, y: 0, width: 328, height: 36))
    for (index, title) in ["允许息屏", "屏幕常亮"].enumerated() {
      let button = DisplayKey(title: title, target: self, action: #selector(change(_:)))
      button.tag = index
      button.isBordered = false
      button.setButtonType(.toggle)
      button.setAccessibilityLabel(title)
      button.toolTip = index == 0 ? "电脑继续运行，屏幕按系统设置休眠" : "电脑继续运行，屏幕保持亮起"
      addSubview(button)
    }
    select(lit)
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let width = (bounds.width - 26) / 2
    for button in subviews.compactMap({ $0 as? DisplayKey }) {
      button.frame = NSRect(x: 10 + CGFloat(button.tag) * (width + 6), y: 3, width: width, height: 30)
    }
  }

  private func select(_ lit: Bool) {
    for button in subviews.compactMap({ $0 as? DisplayKey }) {
      let selected = (button.tag == 1) == lit
      button.state = selected ? .on : .off
      button.setAccessibilitySelected(selected)
      button.needsDisplay = true
    }
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  @objc private func change(_ sender: NSButton) {
    if sender.state == .off { select(sender.tag == 1); return }
    if running { enclosingMenuItem?.menu?.cancelTracking() }
    let lit = sender.tag == 1
    if apply(lit) { select(lit) }
    else { select(!lit); enclosingMenuItem?.menu?.cancelTracking() }
  }
}
