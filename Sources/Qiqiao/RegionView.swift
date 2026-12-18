import AppKit

// Mouse coordinates and frames stay in local, bottom-left-origin AppKit points.
// Snap deltas from the original drag, never from the previous mouse event.
struct RegionGrid {
  let bounds: CGRect
  let scale: CGFloat

  init(bounds: CGRect, scale: CGFloat) {
    self.bounds = bounds
    self.scale = scale.isFinite && scale > 0 ? scale : 1
  }

  private func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }

  func aligned(_ value: CGRect) -> CGRect {
    let r = value.standardized.intersection(bounds)
    guard !r.isEmpty, !r.isInfinite else { return .zero }
    let left = snap(r.minX)
    let bottom = snap(r.minY)
    return CGRect(x: left, y: bottom, width: snap(r.maxX) - left, height: snap(r.maxY) - bottom)
      .intersection(bounds)
  }

  func candidate(_ suggestions: [CGRect], at point: CGPoint) -> CGRect? {
    for value in suggestions where value.contains(point) {
      let frame = aligned(value)
      if !frame.isEmpty { return frame }
    }
    return nil
  }

  func fixed(_ pixels: CGSize, at point: CGPoint) -> CGRect? {
    guard pixels.width.isFinite, pixels.height.isFinite,
      pixels.width.rounded() >= 1, pixels.height.rounded() >= 1
    else { return nil }
    let w = pixels.width.rounded() / scale
    let h = pixels.height.rounded() / scale
    guard w <= bounds.width, h <= bounds.height else { return nil }
    let x = min(bounds.maxX - w, max(bounds.minX, snap(point.x - w / 2)))
    let y = min(bounds.maxY - h, max(bounds.minY, snap(point.y - h / 2)))
    return CGRect(x: x, y: y, width: w, height: h)
  }

  func move(_ rect: CGRect, x: CGFloat, y: CGFloat) -> CGRect {
    let dx = min(bounds.maxX - rect.maxX, max(bounds.minX - rect.minX, snap(x)))
    let dy = min(bounds.maxY - rect.maxY, max(bounds.minY - rect.minY, snap(y)))
    return rect.offsetBy(dx: dx, dy: dy)
  }

  struct Handle {
    let x: Int
    let y: Int
    let point: CGPoint
    let cursor: NSCursor.FrameResizePosition
    var hit: CGRect { CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12) }
  }

  static func handles(_ r: CGRect) -> [Handle] {
    guard !r.isEmpty else { return [] }
    func handle(_ x: Int, _ y: Int, _ c: NSCursor.FrameResizePosition) -> Handle {
      let point = CGPoint(
        x: r.midX + CGFloat(x) * r.width / 2, y: r.midY + CGFloat(y) * r.height / 2)
      return Handle(x: x, y: y, point: point, cursor: c)
    }
    return [
      handle(-1, 1, .topLeft), handle(0, 1, .top), handle(1, 1, .topRight),
      handle(-1, 0, .left), handle(1, 0, .right),
      handle(-1, -1, .bottomLeft), handle(0, -1, .bottom), handle(1, -1, .bottomRight),
    ]
  }

  enum Gesture {
    case create, move
    case resize(Handle)

    static func hit(_ point: CGPoint, in rect: CGRect) -> Gesture {
      let matches = RegionGrid.handles(rect).filter { $0.hit.contains(point) }
      func distance(_ h: Handle) -> CGFloat { hypot(point.x - h.point.x, point.y - h.point.y) }
      if let closest = matches.min(by: { distance($0) < distance($1) }) {
        return .resize(closest)
      }
      return rect.contains(point) ? .move : .create
    }
  }

  func drag(_ gesture: Gesture, original r: CGRect, start: CGPoint, end: CGPoint, minimum: CGFloat)
    -> CGRect
  {
    let dx = snap(end.x - start.x)
    let dy = snap(end.y - start.y)
    switch gesture {
    case .create:
      return aligned(
        CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y))
    case .move:
      return move(r, x: dx, y: dy)
    case .resize(let h):
      let size = max(1, ceil(minimum * scale)) / scale
      let left = h.x < 0 ? min(r.maxX - size, max(bounds.minX, r.minX + dx)) : r.minX
      let right = h.x > 0 ? max(r.minX + size, min(bounds.maxX, r.maxX + dx)) : r.maxX
      let bottom = h.y < 0 ? min(r.maxY - size, max(bounds.minY, r.minY + dy)) : r.minY
      let top = h.y > 0 ? max(r.minY + size, min(bounds.maxY, r.maxY + dy)) : r.maxY
      return CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
    }
  }
}

enum RegionAction: Int, CaseIterable {
  case box, ellipse, line, arrow, pen, mosaic, redact, highlight, label, number
  case undo, redo, cancel, scroll, text, qr, eyedropper, annotate, pin, save, copy

  static let drawingKeys: [String: Self] = [
    "1": .box, "2": .ellipse, "3": .line, "4": .arrow, "5": .pen,
    "6": .mosaic, "7": .redact, "8": .highlight, "9": .label, "0": .number,
  ]
  var info: (String, String, Ink?) {
    switch self {
    case .box: ("rectangle", "矩形", .box)
    case .ellipse: ("circle", "椭圆", .ellipse)
    case .line: ("line.diagonal", "直线", .line)
    case .arrow: ("arrow.up.left", "箭头", .arrow)
    case .pen: ("pencil", "画笔", .pen)
    case .mosaic: ("square.grid.3x3.fill", "马赛克 · 磨砂玻璃模糊", .mosaic)
    case .redact: ("rectangle.fill", "实色遮挡", .redact)
    case .highlight: ("highlighter", "高亮", .highlight)
    case .label: ("character.cursor.ibeam", "文字标注", .label)
    case .number: ("1.circle", "编号", .number)
    case .undo: ("arrow.uturn.backward", "撤销 ⌘Z", nil)
    case .redo: ("arrow.uturn.forward", "重做 ⇧⌘Z", nil)
    case .cancel: ("xmark", "取消 Esc", nil)
    case .scroll: ("arrow.down.to.line.compact", "长截图 S", nil)
    case .text: ("text.viewfinder", "提取文字 O", nil)
    case .qr: ("qrcode.viewfinder", "二维码 Q", nil)
    case .eyedropper: ("eyedropper", "取色 I · 点击选区复制色值", nil)
    case .annotate: ("slider.horizontal.3", "继续编辑 ⌘E", nil)
    case .pin: ("pin", "贴图 T", nil)
    case .save: ("square.and.arrow.down", "保存… ⌘S", nil)
    case .copy: ("doc.on.doc", "复制 ↩ / C", nil)
    }
  }
}

// Symbol-specific alignment insets can extend a borderless button beyond
// the toolbar. Keep all tools on the same visual and clickable grid.
private final class RegionButton: NSButton {
  override var alignmentRectInsets: NSEdgeInsets { .init() }
  private var hoverArea: NSTrackingArea?
  var hint = ""
  var onHover: ((NSButton, Bool) -> Void)?
  private var hovered = false {
    didSet {
      guard hovered != oldValue else { return }
      needsDisplay = true
      onHover?(self, hovered)
    }
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverArea { removeTrackingArea(hoverArea) }
    let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    hoverArea = area
  }
  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }
  override func draw(_ dirtyRect: NSRect) {
    if isEnabled && (hovered || isHighlighted) {
      NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.16 : 0.08).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
    }
    super.draw(dirtyRect)
  }
}

final class RegionView: NSView {
  var action: ((CGRect, RegionAction) -> Void)?
  private var pickingColor = false
  private var colorFeedback: String?
  var colorBoard: () -> NSPasteboard = { .general }
  private var toolbar: NSStackView?
  private weak var hoveredButton: RegionButton?
  private var lastHintBox = CGRect.zero
  private func updateButtonHint(_ button: NSButton, entered: Bool) {
    guard let bar = toolbar, !bar.isHidden, entered || hoveredButton === button else { return }
    hoveredButton = entered ? button as? RegionButton : nil
    // Only invalidate the label strip. A full Retina overlay redraw for every
    // crossed icon would waste a screen-sized backing store.
    if lastHintBox.isEmpty { needsDisplay = true }
    else { setNeedsDisplay(lastHintBox.insetBy(dx: -2, dy: -2)) }
  }
  private(set) var tool: Ink?
  private var history = MarkHistory()
  private var stroke: Mark?
  private var focusedMark: Int?
  private var adjustment: (index: Int, start: CGPoint, handle: Int?)?
  private let palette = NSStackView()
  private var activeInk: Ink? { focusedMark.map { marks[$0].ink } ?? tool }
  private let styleKey = "capture.styles.v1"
  private func defaultStyle(_ ink: Ink) -> MarkStyle {
    MarkStyle.load(ink, from: UserDefaults.standard.data(forKey: styleKey) ?? Data())
  }
  private let widths = NSSegmentedControl(labels: ["细", "中", "粗"], trackingMode: .selectOne, target: nil, action: nil)
  private let levels: [CGFloat] = [0.7, 1, 1.7]
  private var canvasSize: CGSize { CGSize(width: rect.width * pixelScale, height: rect.height * pixelScale) }

  private func prepare(_ mark: inout Mark) {
    mark.style = defaultStyle(mark.ink)
    mark.strokeReference = max(3 * pixelScale, Mark.baseThickness(canvasSize))
  }

  private func updateStyle(_ edit: (inout MarkStyle) -> Void) {
    guard let ink = activeInk, ink.allowsStyle, adjustment == nil, stroke == nil else { return }
    if let i = focusedMark {
      history.change { edit(&$0[i].style) }
    } else {
      var style = defaultStyle(ink)
      edit(&style)
      let defaults = UserDefaults.standard
      defaults.set(style.saving(ink, in: defaults.data(forKey: styleKey) ?? Data()), forKey: styleKey)
    }
    positionToolbar()
    needsDisplay = true
  }

  @objc private func changeWidth(_ sender: NSSegmentedControl) {
    guard levels.indices.contains(sender.selectedSegment) else { return }
    updateStyle { $0.weight = levels[sender.selectedSegment] }
  }

  @objc private func chooseColor(_ sender: NSButton) {
    updateStyle { $0.pigment = Pigment.allCases[sender.tag] }
  }

  private var field: NSTextField?
  private var captionPoint = CGPoint.zero
  var marks: [Mark] { history.marks }

  private func decorate(_ bar: NSStackView) {
    bar.spacing = 2
    bar.edgeInsets = NSEdgeInsets(top: 5, left: 7, bottom: 5, right: 7)
    bar.wantsLayer = true
    effectiveAppearance.performAsCurrentDrawingAppearance {
      bar.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }
    bar.layer?.cornerRadius = 14
    bar.layer?.cornerCurve = .continuous
    bar.layer?.borderWidth = 1 / max(1, window?.backingScaleFactor ?? 1)
    bar.layer?.borderColor = NSColor.gray.withAlphaComponent(0.32).cgColor
    bar.layer?.shadowOpacity = 0.16
    bar.layer?.shadowRadius = 5
    bar.layer?.shadowOffset = CGSize(width: 0, height: -2)
  }

  private func buildBar() -> NSStackView {
    let bar = NSStackView()
    decorate(bar)
    let side = min(32, floor((bounds.width - 90) / CGFloat(RegionAction.allCases.count)))
    // Keep destructive exit away from the undo/redo pair. Tags stay stable.
    for choice in [.cancel] + RegionAction.allCases.filter({ $0 != .cancel }) {
      if [.box, .undo, .scroll, .save].contains(choice) {
        let line = NSBox()
        line.boxType = .separator
        line.heightAnchor.constraint(equalToConstant: 18).isActive = true
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        bar.addArrangedSubview(line)
      }
      let (symbol, label, _) = choice.info
      let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(size: NSSize(width: 16, height: 16))
      let button = RegionButton(image: icon, target: self, action: #selector(chooseAction(_:)))
      button.isBordered = false
      button.imageScaling = .scaleProportionallyDown
      button.symbolConfiguration = .init(pointSize: 16, weight: .medium)
      button.widthAnchor.constraint(equalToConstant: max(14, side)).isActive = true
      button.heightAnchor.constraint(equalToConstant: 30).isActive = true
      button.wantsLayer = true
      button.layer?.cornerRadius = 8
      button.layer?.cornerCurve = .continuous
      button.tag = choice.rawValue
      button.refusesFirstResponder = true
      button.hint = RegionAction.drawingKeys.first { $0.value == choice }.map { label + "  ·  " + $0.key } ?? label
      button.onHover = { [weak self] button, entered in self?.updateButtonHint(button, entered: entered) }
      button.setAccessibilityHelp(button.hint)
      button.setAccessibilityLabel(label)
      bar.addArrangedSubview(button)
    }
    widths.target = self
    widths.action = #selector(changeWidth(_:))
    widths.controlSize = .small
    widths.refusesFirstResponder = true
    widths.setAccessibilityLabel("标注粗细或字号")
    widths.toolTip = "选中标注后调节粗细或字号"
    addSubview(bar)
    decorate(palette)
    palette.spacing = 4
    palette.addArrangedSubview(widths)
    for (index, color) in Pigment.allCases.enumerated() {
      let button = RegionButton(frame: .zero)
      button.isBordered = false
      button.title = ""
      button.target = self
      button.action = #selector(chooseColor(_:))
      button.tag = index
      button.refusesFirstResponder = true
      button.hint = color.rawValue + "色"
      button.setAccessibilityLabel(button.hint)
      button.onHover = { [weak self] button, entered in self?.updateButtonHint(button, entered: entered) }
      button.widthAnchor.constraint(equalToConstant: 24).isActive = true
      button.heightAnchor.constraint(equalToConstant: 24).isActive = true
      button.wantsLayer = true
      button.layer?.backgroundColor = color.color
      button.layer?.cornerRadius = 12
      button.layer?.borderWidth = 1
      button.layer?.borderColor = NSColor.gray.withAlphaComponent(0.35).cgColor
      button.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
      button.symbolConfiguration = .init(pointSize: 12, weight: .bold)
      button.imagePosition = .imageOnly
      palette.addArrangedSubview(button)
    }
    addSubview(palette)
    toolbar = bar
    return bar
  }

  private(set) var scrollNotice: String?
  private var scrollFits: Bool {
    min(rect.width, rect.height) * grid.scale >= CGFloat(ScanLines.minimumPixels)
  }
  private var scrollRestriction: String? {
    if !scrollFits {
      return "请扩大截图范围"
    }
    if !marks.isEmpty || field != nil { return "长截图完成后可重新标注" }
    return nil
  }

  private lazy var clearForScroll = NSButton(title: "清除标注并开始长截图", target: self, action: #selector(confirmScroll))

  @objc private func confirmScroll() {
    guard clearForScroll.superview != nil, !marks.isEmpty, valid, stroke == nil, drag == nil else { return }
    focusedMark = nil
    history.change { $0.removeAll() }
    positionToolbar()
    performSelection(.scroll)
  }

  private func positionToolbar() {
    refreshMosaic()
    clearForScroll.removeFromSuperview()
    scrollNotice = nil
    guard action != nil, valid, drag == nil, !choosingWindows else {
      hoveredButton = nil
      toolbar?.isHidden = true
      palette.isHidden = true
      return
    }
    let bar = toolbar ?? buildBar()
    for case let button as NSButton in bar.arrangedSubviews {
      guard let choice = RegionAction(rawValue: button.tag) else { continue }
      switch choice {
      case .scroll:
        let hint = scrollRestriction.map { "长截图  ·  " + $0 } ?? choice.info.1
        (button as? RegionButton)?.hint = hint
        button.setAccessibilityHelp(hint)
      case .undo: button.isEnabled = history.canUndo
      case .redo: button.isEnabled = history.canRedo
      default: break
      }
      let active = pickingColor ? choice == .eyedropper : activeInk != nil && choice.info.2 == activeInk
      let accent = NSColor(srgbRed: 0.79, green: 0.24, blue: 0.052, alpha: 1)
      button.layer?.backgroundColor = choice == .copy ? accent.cgColor :
        active ? accent.withAlphaComponent(0.14).cgColor : nil
      button.layer?.borderWidth = active ? 1 : 0
      button.layer?.borderColor = accent.withAlphaComponent(0.44).cgColor
      button.contentTintColor = choice == .cancel ? .systemRed : choice == .copy ? .white :
        active ? .systemOrange : .labelColor
      if choice.info.2 != nil { button.setAccessibilityValue(active as NSNumber) }
    }
    bar.isHidden = false
    let size = bar.fittingSize
    bar.frame = captureToolbarFrame(selection: rect, available: bounds, size: size)
    bar.layoutSubtreeIfNeeded()
    guard let ink = activeInk, ink.allowsStyle,
      let anchor = bar.arrangedSubviews.compactMap({ $0 as? NSButton }).first(where: {
        RegionAction(rawValue: $0.tag)?.info.2 == ink
      }) else {
      palette.isHidden = true
      return
    }
    let style = focusedMark.map { marks[$0].style } ?? defaultStyle(ink)
    widths.isHidden = ink == .highlight || ink == .redact
    widths.selectedSegment = levels.firstIndex(of: style.weight) ?? 1
    for case let button as RegionButton in palette.arrangedSubviews {
      let selected = Pigment.allCases[button.tag] == style.pigment
      button.contentTintColor = selected ? (style.pigment == .yellow || style.pigment == .white ? .black : .white) : .clear
      button.setAccessibilityValue(selected as NSNumber)
    }
    palette.isHidden = false
    let center = convert(anchor.bounds, from: anchor).midX
    palette.frame = capturePaletteFrame(anchor: center, bar: bar.frame, selection: rect,
      available: bounds, size: palette.fittingSize)
    palette.layoutSubtreeIfNeeded()
  }

  @objc private func chooseAction(_ sender: NSButton) {
    if let choice = RegionAction(rawValue: sender.tag) { performSelection(choice) }
  }
  private func performSelection(_ choice: RegionAction) {
    if choice == .cancel { cancelled?(); return }
    guard valid, drag == nil, stroke == nil, adjustment == nil else { return }
    finishCaption()
    colorFeedback = nil
    let wasPicking = pickingColor
    pickingColor = false
    if choice == .eyedropper, still != nil {
      focusedMark = nil
      tool = nil
      pickingColor = !wasPicking
      window?.makeFirstResponder(self)
      window?.invalidateCursorRects(for: self)
    } else if let ink = choice.info.2 {
      let deselect = activeInk == ink && tool == ink
      focusedMark = nil
      tool = deselect ? nil : ink
      window?.makeFirstResponder(self)
      window?.invalidateCursorRects(for: self)
    } else if choice == .undo {
      focusedMark = nil
      history.undo()
    } else if choice == .redo {
      focusedMark = nil
      history.redo()
    } else {
      if choice == .scroll, let reason = scrollRestriction {
        scrollNotice = reason
        if !marks.isEmpty, let bar = toolbar, let anchor = bar.arrangedSubviews.compactMap({ $0 as? NSButton })
          .first(where: { $0.tag == RegionAction.scroll.rawValue }), scrollFits {
          palette.isHidden = true
          clearForScroll.title = marks.contains { $0.ink == .redact || $0.ink == .mosaic }
            ? "移除遮挡和标注，开始长截图" : "清除标注并开始长截图"
          clearForScroll.sizeToFit()
          clearForScroll.frame = capturePaletteFrame(anchor: convert(anchor.bounds, from: anchor).midX,
            bar: bar.frame, selection: rect, available: bounds, size: clearForScroll.frame.size)
          addSubview(clearForScroll)
        }
        needsDisplay = true
        return
      }
      action?(rect, choice)
      return
    }
    positionToolbar()
    updateAccessibility()
    needsDisplay = true
  }

  private func unit(_ point: CGPoint) -> CGPoint {
    CGPoint(x: min(1, max(0, (point.x - rect.minX) / rect.width)),
            y: min(1, max(0, (rect.maxY - point.y) / rect.height)))
  }

  private func startMark(_ ink: Ink, at point: CGPoint) {
    let start = unit(point)
    if ink == .label {
      captionPoint = start
      let input = NSTextField(frame: CGRect(x: min(point.x, bounds.maxX - 224),
        y: max(0, point.y - 24), width: 220, height: 28))
      input.placeholderString = "输入文字，回车完成"
      input.target = self
      input.action = #selector(finishCaption)
      field = input
      addSubview(input)
      window?.makeFirstResponder(input)
      positionToolbar()
      return
    }
    var mark = Mark(ink: ink, points: [start])
    prepare(&mark)
    if ink == .number { mark.caption = Mark.nextNumber(marks) }
    stroke = mark
    needsDisplay = true
  }

  @objc private func finishCaption() {
    guard let input = field else { return }
    field = nil
    let text = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    input.removeFromSuperview()
    window?.makeFirstResponder(self)
    if !text.isEmpty {
      var mark = Mark(ink: .label, points: [captionPoint], caption: text)
      prepare(&mark)
      history.change { $0.append(mark) }
      focusedMark = marks.count - 1
    }
    positionToolbar()
    needsDisplay = true
  }

  private func drawMarks() {
    guard !marks.isEmpty || stroke != nil, let c = NSGraphicsContext.current?.cgContext else { return }
    c.saveGState()
    defer { c.restoreGState() }
    c.clip(to: rect)
    c.translateBy(x: rect.minX, y: rect.maxY)
    c.scaleBy(x: 1 / grid.scale, y: -1 / grid.scale)
    let size = CGSize(width: rect.width * grid.scale, height: rect.height * grid.scale)
    for mask in [false, true] {
      for (i, mark) in marks.enumerated() where i != adjustment?.index && (mark.ink == .redact) == mask {
        mark.draw(c, size: size, mosaic: mosaic)
      }
      if let stroke, (stroke.ink == .redact) == mask { stroke.draw(c, size: size, mosaic: mosaic) }
    }
    if let i = focusedMark { (stroke ?? marks[i]).drawHandles(c, size: size, unit: pixelScale) }
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if action != nil, valid, field == nil, !choosingWindows, !reselecting,
      pendingWindow == nil, drag == nil, stroke == nil, event.modifierFlags.contains(.command) {
      switch event.charactersIgnoringModifiers?.lowercased() {
      case "z": performSelection(event.modifierFlags.contains(.shift) ? .redo : .undo); return true
      case "e" where event.modifierFlags.intersection([.control, .shift, .option]).isEmpty:
        if !event.isARepeat { performSelection(.annotate) }
        return true
      case "s": performSelection(.save); return true
      case "c": performSelection(.copy); return true
      default: break
      }
    }
    return super.performKeyEquivalent(with: event)
  }

  var minimum: CGFloat = CGFloat(ScanLines.minimumPixels)
  func configureLongCapture(scale: CGFloat) {
    pixelScale = scale
    minimum = CGFloat(ScanLines.minimumPixels) / grid.scale
  }
  var editingEnabled = false {
    didSet {
      setAccessibilityElement(editingEnabled)
      setAccessibilityRole(.group)
      updateAccessibility()
      needsDisplay = true
    }
  }
  private var reselecting = false
  var beganSelection: (() -> Void)?
  var windowsOnly = false {
    didSet {
      focusedWindow = nil
      pendingWindow = nil
      needsDisplay = true
      updateAccessibility()
    }
  }
  private var focusedWindow: CGWindowID?
  var windowTargets: [WindowSurface] = [] {
    didSet {
      focusedWindow = nil
      pendingWindow = nil
      needsDisplay = true
      updateAccessibility()
    }
  }
  var chosenWindows: [CGWindowID] = [] {
    didSet {
      guard oldValue != chosenWindows else { return }
      pendingWindow = nil
      hover = nil
      needsDisplay = true
      updateAccessibility()
      if window != nil { NSAccessibility.post(element: self, notification: .valueChanged) }
    }
  }
  var toggleWindow: ((CGWindowID) -> Void)? {
    didSet {
      pendingWindow = nil
      needsDisplay = true
      updateAccessibility()
    }
  }
  var confirmWindows: (() -> Void)?
  var verifyWindowHit: ((CGWindowID, CGPoint) -> Bool)?
  private var pendingWindow: (id: CGWindowID, start: CGPoint)?

  private var allowsWindows: Bool {
    editingEnabled && !reselecting && fixedPixels == nil && toggleWindow != nil && rect.isEmpty
      && drag == nil
  }
  private var dedicated: Bool { editingEnabled && windowsOnly && !reselecting }
  private var choosingWindows: Bool { dedicated || (allowsWindows && !chosenWindows.isEmpty) }

  private var focusDescription: String? {
    guard let focusedWindow,
      let index = windowTargets.firstIndex(where: { $0.number == focusedWindow })
    else { return nil }
    let order = chosenWindows.firstIndex(of: focusedWindow).map { "已选第 \($0 + 1) 项" } ?? "未选"
    return "本屏窗口 \(index + 1)/\(windowTargets.count)，" + order
  }

  private func focusNext(backwards: Bool) {
    let targets = windowTargets.filter {
      $0.number != kCGNullWindowID && !$0.bounds.isInfinite && bounds.intersects($0.bounds)
    }
    guard !targets.isEmpty else { return }
    let current = targets.firstIndex { $0.number == focusedWindow } ?? (backwards ? 0 : -1)
    let next = (current + (backwards ? -1 : 1) + targets.count) % targets.count
    focusedWindow = targets[next].number
    hover = nil
    needsDisplay = true
    updateAccessibility()
    if window != nil { NSAccessibility.post(element: self, notification: .valueChanged) }
  }

  private func target(at point: CGPoint) -> WindowSurface? {
    guard bounds.contains(point) else { return nil }
    return windowTargets.first {
      $0.number != kCGNullWindowID && !$0.bounds.isInfinite && $0.bounds.contains(point)
    }
  }

  private func updateAccessibility() {
    guard editingEnabled else { return }
    setAccessibilityLabel(reselecting ? "重新选择截图区域" : choosingWindows ? "多窗口截图" : "截图选区")
    setAccessibilityHelp(selectionHint)
    setAccessibilityValue(
      choosingWindows
        ? "已选 \(chosenWindows.count) 个窗口，可能包含被遮挡内容。" + (focusDescription ?? "")
        : valid ? dimensions(of: rect) : hover.map { "窗口 · " + dimensions(of: $0) } ?? "尚未选取")
  }

  func configureCapture(
    on display: ShotDisplay, previous area: ShotArea?, options: ShotOptions, reselect: Bool,
    pickWindow: @escaping () -> Void
  ) {
    editingEnabled = true
    pixelScale = display.scale
    minimum = 1 / display.scale
    previous = area?.previous(on: display)
    fixedPixels = reselect ? nil : options.preset.pixels
    windowPicker = reselect ? nil : pickWindow
    reselecting = reselect
    updateAccessibility()
    guard reselect else { return }
    if let previous, bounds.contains(previous) { rect = grid.aligned(previous) }
  }

  var pixelScale: CGFloat = 1
  var previous: CGRect?
  var suggestions: [CGRect] = []
  var fixedPixels: CGSize?
  var freeze: ((Int?) async throws -> SelectionStill)?
  var freezeFailed: ((Error) -> Void)?
  var stillTask: Task<SelectionStill, Error>?
  private var still: SelectionStill?
  // The screen as it was at the hotkey. It is read before this panel takes
  // the pointer or key focus, so a tooltip or hover card that was showing is
  // part of it, and every later region of this session is cropped from it.
  private var opening: SelectionStill?
  private var openingTask: Task<SelectionStill, Error>?
  /// True while the opening frame is being read and the panel must stay inert.
  private(set) var awaitsOpeningFrame = false
  /// The panel may take the pointer and key focus from now on.
  var openingFrameRead: (() -> Void)?
  var delayedPreview: ((Int?) async throws -> SelectionStill)?
  private struct MosaicKey: Equatable {
    let rect: CGRect
    let masks: [Mark]
  }
  private var mosaicKey: MosaicKey?
  private(set) var mosaicTask: Task<Void, Never>?
  private var mosaic: CGImage?

  private func clearMosaic() {
    mosaicTask?.cancel()
    mosaicTask = nil
    mosaicKey = nil
    mosaic = nil
  }

  private func refreshMosaic() {
    guard drag == nil, valid, tool == .mosaic || marks.contains(where: { $0.ink == .mosaic }),
      let display = stillDisplay, let area = try? ShotArea(rect, on: display),
      still != nil || delayedPreview != nil
    else {
      clearMosaic()
      return
    }
    let key = MosaicKey(rect: rect, masks: marks.filter { $0.ink == .redact })
    guard key != mosaicKey else { return }
    clearMosaic()
    mosaicKey = key
    mosaicTask = Task { [weak self, still, delayedPreview, snappedIndex] in
      do {
        let frame: SelectionStill
        if let still { frame = still }
        else if let delayedPreview { frame = try await delayedPreview(snappedIndex) }
        else { return }
        let grid = try await frame.frosted(area, masks: key.masks)
        try Task.checkCancellation()
        self?.mosaic = grid
        self?.needsDisplay = true
      } catch {
        if !Task.isCancelled { self?.mosaicKey = nil }
      }
    }
  }

  func discardStill(keepOpening: Bool = true) {
    clearMosaic()
    stillTask?.cancel()
    stillTask = nil
    pickingColor = false
    colorFeedback = nil
    still = nil
    if !keepOpening {
      openingTask?.cancel()
      openingTask = nil
      opening = nil
      awaitsOpeningFrame = false
      openingFrameRead = nil
    }
  }
  // Reads the opening frame at once, before there is any selection.
  func freezeOpeningFrame() {
    guard let freeze, openingTask == nil else { return }
    awaitsOpeningFrame = true
    let index = snappedIndex
    let task = Task { [weak self] in
      do {
        try Task.checkCancellation()
        let frame = try await freeze(index)
        try Task.checkCancellation()
        self?.opening = frame
        self?.still = frame
        self?.refreshMosaic()
        self?.openingFrameArrived()
        self?.needsDisplay = true
        return frame
      } catch {
        if !Task.isCancelled { self?.freezeFailed?(error) }
        throw error
      }
    }
    openingTask = task
    if stillTask == nil { stillTask = task }
  }

  private func openingFrameArrived() {
    guard awaitsOpeningFrame else { return }
    awaitsOpeningFrame = false
    openingFrameRead?()
  }

  // The opening frame did not arrive in time. A panel must never stay inert.
  func openingFrameTimedOut() { openingFrameArrived() }

  func freezeSelection() {
    guard let freeze, valid else { return }
    // A region of this session keeps the opening frame. Reading again would
    // capture the live screen, where the tooltip has meanwhile been closed.
    if let opening, snappedIndex == nil {
      guard still == nil || still?.image !== opening.image else { return }
      still = opening
      stillTask = openingTask
      refreshMosaic()
      needsDisplay = true
      return
    }
    guard stillTask == nil else { return }
    let index = snappedIndex
    stillTask = Task { [weak self] in
      do {
        try Task.checkCancellation()
        let frame = try await freeze(index)
        try Task.checkCancellation()
        self?.still = frame
        self?.refreshMosaic()
        self?.needsDisplay = true
        return frame
      } catch {
        if !Task.isCancelled { self?.freezeFailed?(error) }
        throw error
      }
    }
  }
  var stillDisplay: ShotDisplay?
  private(set) var snappedIndex: Int?
  private var clickIndex: Int?
  private(set) var hover: CGRect? {
    didSet {
      if oldValue != hover {
        needsDisplay = true
        updateAccessibility()
      }
    }
  }
  private var tracking: NSTrackingArea?
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking {
      removeTrackingArea(tracking)
      self.tracking = nil
    }
    guard editingEnabled, !suggestions.isEmpty || !windowTargets.isEmpty, fixedPixels == nil else {
      return
    }
    let area = NSTrackingArea(
      rect: .zero,
      options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect], owner: self)
    tracking = area
    addTrackingArea(area)
  }
  override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
  override func mouseExited(with event: NSEvent) { hover = nil }
  override func mouseMoved(with event: NSEvent) {
    updateHover(at: convert(event.locationInWindow, from: nil), flags: event.modifierFlags)
  }

  func updateHover(at point: CGPoint, flags: NSEvent.ModifierFlags) {
    guard editingEnabled, fixedPixels == nil, drag == nil, !valid else { return }
    if dedicated {
      let id = target(at: point)?.number
      if id != focusedWindow {
        focusedWindow = id
        updateAccessibility()
        needsDisplay = true
      }
      hover = nil
    } else if choosingWindows || (allowsWindows && flags.contains(.shift)) {
      hover = target(at: point).map { grid.aligned($0.bounds) }
    } else {
      hover = grid.candidate(suggestions, at: point)
    }
  }
  var selected: ((CGRect) -> Void)?
  var cancelled: (() -> Void)?
  var windowPicker: (() -> Void)?
  private var grid: RegionGrid { RegionGrid(bounds: bounds, scale: pixelScale) }
  private var drag: (gesture: RegionGrid.Gesture, rect: CGRect, start: CGPoint)? { didSet { positionToolbar() } }
  var rect = CGRect.zero {
    didSet {
      if oldValue != rect {
        if snappedIndex != nil || rect.isEmpty { discardStill() }
        snappedIndex = nil
        freezeSelection()
      }
      needsDisplay = true
      if editingEnabled {
        positionToolbar()
        window?.invalidateCursorRects(for: self)
        updateAccessibility()
        if oldValue.isEmpty && valid { beganSelection?() }
      }
    }
  }
  private var valid: Bool {
    !rect.isEmpty && rect.width >= minimum && rect.height >= minimum && bounds.contains(rect)
  }
  private func dimensions(of rect: CGRect) -> String {
    "\(Int((rect.width * grid.scale).rounded())) × \(Int((rect.height * grid.scale).rounded())) 像素"
  }
  override var acceptsFirstResponder: Bool { editingEnabled }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func resetCursorRects() {
    addCursorRect(bounds, cursor: .crosshair)
    guard editingEnabled, valid else { return }
    if pickingColor || tool != nil || !marks.isEmpty { return }
    if rect != bounds { addCursorRect(rect, cursor: .openHand) }
    guard fixedPixels == nil else { return }
    for h in RegionGrid.handles(rect) {
      addCursorRect(
        h.hit.intersection(bounds),
        cursor: .frameResize(position: h.cursor, directions: [.inward, .outward]))
    }
  }
  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    colorFeedback = nil
    if pickingColor {
      guard rect.contains(point) else { return }
      defer { needsDisplay = true }
      guard let display = stillDisplay, let still, let area = try? ShotArea(rect, on: display),
        let image = try? still.crop(area),
        let color = EditorColor.sample(image, at: CGPoint(x: point.x - rect.minX, y: rect.maxY - point.y),
          in: rect.size, marks: marks, mosaic: mosaic, previewMasks: mosaicKey?.masks ?? [])
      else { colorFeedback = "暂时无法取色，请重试"; return }
      let hex = color.text(.hex)
      performSelection(.eyedropper)
      colorFeedback = Clip.writePlain(hex, to: colorBoard()) == nil ? "复制失败" : "已复制 " + hex
      return
    }
    if editingEnabled {
      window?.makeKey()
      window?.makeFirstResponder(self)
    }
    clickIndex = nil
    hover = nil
    pendingWindow = nil
    finishCaption()
    if valid, !marks.isEmpty {
      let location = CGPoint(x: (point.x - rect.minX) * pixelScale, y: (rect.maxY - point.y) * pixelScale)
      let handle = focusedMark.flatMap { marks[$0].handle(at: location, size: canvasSize, radius: 8 * pixelScale) }
      let hit = handle != nil ? focusedMark : history.selection(at: location, size: canvasSize, tolerance: 5 * pixelScale)
      focusedMark = nil
      if let i = hit, handle != nil || (rect.contains(point) && tool != .redact && tool != .mosaic) {
        focusedMark = i
        adjustment = (i, point, handle)
        stroke = marks[i]
        positionToolbar()
        needsDisplay = true
        return
      }
      positionToolbar()
      needsDisplay = true
    }
    if let tool, valid, rect.contains(point) {
      startMark(tool, at: point)
      return
    }
    if !marks.isEmpty { return }
    if allowsWindows && (dedicated || event.modifierFlags.contains(.shift)) {
      let item = target(at: point)
      if dedicated {
        focusedWindow = item?.number
        updateAccessibility()
        needsDisplay = true
      }
      if let item { pendingWindow = (item.number, point) }
      return
    }
    guard !choosingWindows else { return }
    if editingEnabled, let fixedPixels {
      if !valid || !rect.contains(point) {
        guard let frame = grid.fixed(fixedPixels, at: point) else { return }
        rect = frame
      }
      drag = (.move, rect, point)
      return
    }
    var gesture: RegionGrid.Gesture = editingEnabled && valid ? .hit(point, in: rect) : .create
    // A full display cannot be moved. Allow drawing a smaller area immediately.
    if case .move = gesture, rect == bounds, event.clickCount < 2 { gesture = .create }
    drag = (gesture, rect, point)
    if case .create = gesture {
      if editingEnabled && fixedPixels == nil {
        clickIndex = suggestions.firstIndex { $0.contains(point) }
        if let clickIndex { hover = grid.aligned(suggestions[clickIndex]) }
      }
      rect = .zero
    }
  }
  override func mouseDragged(with event: NSEvent) {
    if let move = adjustment {
      let point = convert(event.locationInWindow, from: nil)
      stroke = marks[move.index].adjusted(CGSize(width: (point.x - move.start.x) * pixelScale,
        height: (move.start.y - point.y) * pixelScale), size: canvasSize, handle: move.handle)
      needsDisplay = true
      return
    }
    if let ink = stroke?.ink {
      let point = unit(convert(event.locationInWindow, from: nil))
      if ink == .pen || stroke?.points.count == 1 { stroke?.points.append(point) }
      else { stroke?.points[1] = point }
      needsDisplay = true
      return
    }
    if let pendingWindow {
      let point = convert(event.locationInWindow, from: nil)
      if hypot(point.x - pendingWindow.start.x, point.y - pendingWindow.start.y) > 3 {
        self.pendingWindow = nil
      }
      return
    }
    guard let drag else { return }
    let end = convert(event.locationInWindow, from: nil)
    if clickIndex != nil {
      if hypot(end.x - drag.start.x, end.y - drag.start.y) <= 3 { return }
      clickIndex = nil
      hover = nil
    }
    rect = grid.drag(
      drag.gesture, original: drag.rect, start: drag.start, end: end, minimum: minimum)
  }
  override func mouseUp(with event: NSEvent) {
    if stroke != nil {
      mouseDragged(with: event)
      if let move = adjustment, let stroke {
        history.change { $0[move.index] = stroke }
        adjustment = nil
      } else if let mark = stroke, mark.ink == .number || mark.points.first != mark.points.last || mark.points.count > 2 {
        history.change { $0.append(mark) }
        focusedMark = marks.count - 1
      }
      stroke = nil
      positionToolbar()
      updateAccessibility()
      needsDisplay = true
      return
    }
    if let pendingWindow {
      self.pendingWindow = nil
      let end = convert(event.locationInWindow, from: nil)
      guard allowsWindows, hypot(end.x - pendingWindow.start.x, end.y - pendingWindow.start.y) <= 3,
        target(at: end)?.number == pendingWindow.id
      else { return }
      guard verifyWindowHit?(pendingWindow.id, end) != false else { return }
      toggleWindow?(pendingWindow.id)
      return
    }
    guard let origin = drag else { return }
    mouseDragged(with: event)
    drag = nil
    if let index = clickIndex {
      clickIndex = nil
      hover = nil
      rect = grid.aligned(suggestions[index])
      snappedIndex = index
      discardStill()
      freezeSelection()
      updateAccessibility()
      return
    }
    updateAccessibility()
    if !editingEnabled
      || (event.clickCount == 2 && origin.rect.contains(origin.start) && rect == origin.rect)
    {
      confirm()
    } else if !valid {
      rect = origin.rect
    }
  }

  private func confirm() {
    guard valid, drag == nil, stroke == nil, adjustment == nil else { return }
    finishCaption()
    selected?(rect)
  }
  override func accessibilityPerformPress() -> Bool {
    guard pendingWindow == nil else { return false }
    if choosingWindows {
      guard !chosenWindows.isEmpty, let confirmWindows else { return false }
      confirmWindows()
      return true
    }
    guard editingEnabled, valid, drag == nil else { return false }
    confirm()
    return true
  }
  override func cancelOperation(_ sender: Any?) {
    if pickingColor { performSelection(.eyedropper); return }
    if editingEnabled, let cancelled {
      drag = nil
      pendingWindow = nil
      cancelled()
    } else {
      super.cancelOperation(sender)
    }
  }
  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53, pickingColor { performSelection(.eyedropper); return }
    if event.keyCode == 53, let cancelled { cancelled(); return }
    guard editingEnabled, event.modifierFlags.intersection([.command, .control, .option]).isEmpty
    else {
      super.keyDown(with: event)
      return
    }
    if event.keyCode == 53 {
      cancelOperation(nil)
      return
    }
    guard drag == nil, pendingWindow == nil, stroke == nil else { return }
    if choosingWindows {
      switch event.keyCode {
      case 36, 76:
        if !chosenWindows.isEmpty { confirmWindows?() }
      case 48 where dedicated: focusNext(backwards: event.modifierFlags.contains(.shift))
      case 49 where dedicated:
        if let focusedWindow, !event.isARepeat { toggleWindow?(focusedWindow) }
      case 51:
        if let last = chosenWindows.last { toggleWindow?(last) }
      default: break
      }
      return
    }
    if action != nil, valid, field == nil, !event.modifierFlags.contains(.shift),
      let key = event.charactersIgnoringModifiers, let choice = RegionAction.drawingKeys[key] {
      if !event.isARepeat { performSelection(choice) }
      return
    }
    let step: CGFloat = (event.modifierFlags.contains(.shift) ? 10 : 1) / grid.scale
    switch event.keyCode {
    case 36, 76:
      guard !event.isARepeat else { return }
      if field != nil { finishCaption() }
      else if action != nil && !reselecting { performSelection(.copy) }
      else { confirm() }
    case 49 where marks.isEmpty: windowPicker?()
    case 123 where valid && marks.isEmpty: rect = grid.move(rect, x: -step, y: 0)
    case 124 where valid && marks.isEmpty: rect = grid.move(rect, x: step, y: 0)
    case 125 where valid && marks.isEmpty: rect = grid.move(rect, x: 0, y: -step)
    case 126 where valid && marks.isEmpty: rect = grid.move(rect, x: 0, y: step)
    default:
      switch event.charactersIgnoringModifiers?.lowercased() {
      case "c" where action != nil: performSelection(.copy)
      case "o" where action != nil: performSelection(.text)
      case "i" where action != nil: performSelection(.eyedropper)
      case "q" where action != nil: performSelection(.qr)
      case "t" where action != nil: performSelection(.pin)
      case "s" where action != nil: performSelection(.scroll)
      case "f" where marks.isEmpty:
        fixedPixels = nil
        hover = nil
        rect = grid.aligned(bounds)
      case "r" where marks.isEmpty:
        if let previous, bounds.contains(previous) {
          fixedPixels = nil
          hover = nil
          rect = grid.aligned(previous)
        }
      default: super.keyDown(with: event)
      }
    }
  }

  var selectionHint: String {
    if pickingColor { return "点击选区复制色值 · Esc 退出取色" }
    if choosingWindows {
      let mode =
        dedicated
        ? (windowTargets.isEmpty ? "本屏没有可选窗口" : "点选增减 · Tab / ⇧Tab 聚焦 · 空格切换")
        : "⇧ 点选增减"
      let focus = focusDescription.map { " · " + $0 } ?? ""
      return "已选 \(chosenWindows.count) 个窗口，可能包含被遮挡内容" + focus
        + "\n" + mode + " · 退格撤销 · 回车确认 · Esc 取消"
    }
    if let i = focusedMark, !marks[i].handles(in: canvasSize).isEmpty {
      return "拖动标注移动 · 拖圆点调整大小 · ⌘Z 撤销 · 回车复制"
    }
    if valid, let tool { return tool.rawValue + " · 回车复制 · ⌘Z 撤销 · ⌘S 保存 · Esc 退出" }
    if !marks.isEmpty { return "⌘Z 撤销 · 回车复制 · ⌘E 继续编辑 · ⌘S 保存 · Esc 退出" }
    let prompt: String
    if valid {
      if reselecting && rect == bounds {
        prompt = "拖选新区域或调整边缘"
      } else {
        prompt = "拖动调整  ·  方向键微调  ·  ⇧ 加速"
      }
    } else if let fixedPixels {
      if let frame = grid.fixed(fixedPixels, at: .zero) {
        prompt = "点击放置 " + dimensions(of: frame)
      } else {
        prompt = "指定尺寸超出屏幕"
      }
    } else {
      prompt = suggestions.isEmpty ? "拖选区域" : "单击选窗口 · 拖动选区域"
    }
    var tips = [prompt]
    if snappedIndex != nil && action != nil { tips.append("窗口截图含被遮挡部分") }
    if allowsWindows && !windowTargets.isEmpty { tips.append("⇧ 点选多个窗口") }
    tips.append("F 全屏")
    if previous != nil { tips.append(reselecting ? "R 恢复原选区" : "R 恢复") }
    if windowPicker != nil { tips.append("空格选窗口") }
    if valid { tips.append(action == nil ? "回车或双击确认" : "回车复制 · 双击或 ⌘E 编辑") }
    tips.append(reselecting ? "Esc 返回编辑" : "Esc 取消")
    return tips.joined(separator: "   ·   ")
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.black.withAlphaComponent(0.23).setFill()
    if choosingWindows {
      drawWindows()
      return
    }
    // The opening frame stays as the backdrop outside the selection as well:
    // a tooltip or hover card that was showing remains visible while selecting.
    if let display = stillDisplay, let context = NSGraphicsContext.current?.cgContext {
      context.saveGState()
      context.interpolationQuality = .none
      if let opening { context.draw(opening.image, in: opening.frame(on: display)) }
      if let still, still.image !== opening?.image, !rect.isEmpty {
        context.clip(to: rect)
        context.draw(still.image, in: still.frame(on: display))
      }
      context.restoreGState()
    }
    // Draw only outside the selection. Clearing the interior erases any content
    // drawn into the same graphics context by a parent or sibling view.
    let shade = NSBezierPath(rect: bounds)
    shade.windingRule = .evenOdd
    let bright = rect.isEmpty ? (hover ?? .zero) : rect
    if !bright.isEmpty { shade.append(NSBezierPath(rect: bright)) }
    shade.fill()
    // A fully clear pixel in a borderless panel can pass clicks to the desktop.
    // The still excludes this panel, including the handles and annotations.
    if editingEnabled && !bright.isEmpty {
      NSColor.black.withAlphaComponent(1.0 / 255).setFill()
      bright.fill(using: .destinationOver)
    }
    if !rect.isEmpty {
      let pixel = 1 / max(window?.backingScaleFactor ?? 1, 1)
      for (inset, color) in [(0.5, NSColor.black), (1.5, NSColor.white)] {
        color.setStroke()
        let path = NSBezierPath(rect: rect.insetBy(dx: -inset * pixel, dy: -inset * pixel))
        path.lineWidth = pixel
        path.stroke()
      }
    }
    guard editingEnabled else {
      if !valid {
        let prompt = minimum == 1 ? "拖选截图区域" : "拖选滚动区域"
        let hint = rect.isEmpty ? prompt : "请扩大截图范围"
        badge(hint + "  ·  Esc 取消", x: bounds.midX, y: bounds.minY + 18, size: 13)
      }
      return
    }
    drawMarks()
    if valid && fixedPixels == nil && marks.isEmpty && tool == nil {
      for h in RegionGrid.handles(rect) {
        let dot = NSBezierPath(ovalIn: h.hit.insetBy(dx: 2, dy: 2))
        NSColor.white.setFill()
        dot.fill()
        NSColor.darkGray.setStroke()
        dot.stroke()
      }
    }
    if !valid, let hover {
      let outline = NSBezierPath(rect: hover.insetBy(dx: 1, dy: 1))
      NSColor.systemOrange.setStroke()
      outline.lineWidth = 2
      outline.stroke()
    }
    if let frame = valid ? rect : hover {
      let above = frame.maxY + 10
      let below = frame.minY - 78
      let labelY =
        above <= bounds.maxY - 32 ? above : (below >= bounds.minY + 6 ? below : frame.maxY - 46)
      let labelBand = CGRect(x: 0, y: labelY, width: bounds.width, height: 32)
      var bar = toolbar.flatMap { $0.isHidden ? nil : (palette.isHidden ? $0.frame : $0.frame.union(palette.frame)) }
      if clearForScroll.superview != nil { bar = bar?.union(clearForScroll.frame) }
      let overlaps = bar?.intersects(labelBand) ?? false
      var insideY = frame.maxY - 46
      if let bar, bar.intersects(frame) {
        insideY = min(insideY, bar.minY - 42)
      }
      badge(dimensions(of: frame), x: frame.midX, y: overlaps ? max(6, insideY) : labelY, size: 14)
      let button = bar == nil ? nil : hoveredButton
      let hint: String
      if let scrollNotice { hint = scrollNotice }
      else if let button { hint = button.hint }
      else if let colorFeedback { hint = colorFeedback }
      else if pickingColor { hint = selectionHint }
      else if bar != nil && !reselecting {
        if field != nil { hint = "正在输入文字" }
        else if let tool { hint = tool.rawValue + "  ·  1–9 / 0 标注  ·  I 取色  ·  ⌘Z 撤销  ·  ↩ 复制" }
        else if snappedIndex != nil { hint = "窗口含被遮挡部分  ·  I 取色  ·  ↩ 复制  ·  I 取色  ·  双击编辑  ·  Esc 取消" }
        else if bounds.width >= 620 && scrollRestriction == nil {
          hint = "↩ 复制  ·  S 长截图  ·  O 提取文字  ·  I 取色  ·  1–9 / 0 标注  ·  Esc 取消"
        } else { hint = "↩ 复制  ·  I 取色  ·  双击编辑  ·  Esc 取消" }
      } else { hint = selectionHint }
      let x = button.map { convert($0.bounds, from: $0).midX } ?? bar?.midX ?? frame.midX
      let sizeY = overlaps ? max(6, insideY) : labelY
      let y = captureHintY(selection: frame, toolbar: bar, dimensionsY: sizeY, bounds: bounds)
      lastHintBox = CGRect(x: bounds.minX, y: y - 2, width: bounds.width, height: 36)
      badge(hint, x: x, y: y, size: 13)
    } else {
      badge(selectionHint, x: bounds.midX, y: bounds.minY + 18, size: 13)
    }
  }

  private func drawWindows() {
    let frames = chosenWindows.enumerated().compactMap { index, id -> (Int, CGRect)? in
      guard let surface = windowTargets.first(where: { $0.number == id }) else { return nil }
      let frame = grid.aligned(surface.bounds)
      return frame.isEmpty ? nil : (index + 1, frame)
    }
    // Intersect the complements. A single even-odd path would shade overlaps twice.
    NSGraphicsContext.saveGraphicsState()
    for (_, frame) in frames {
      let outside = NSBezierPath(rect: bounds)
      outside.windingRule = .evenOdd
      outside.append(NSBezierPath(rect: frame))
      outside.addClip()
    }
    bounds.fill()
    NSGraphicsContext.restoreGraphicsState()

    for (_, frame) in frames {
      NSColor.systemOrange.setStroke()
      let path = NSBezierPath(rect: frame)
      path.lineWidth = 3
      path.stroke()
    }
    let focused = windowTargets.first { $0.number == focusedWindow }.map { grid.aligned($0.bounds) }
    if let hover = focused ?? hover, !hover.isEmpty {
      NSColor.white.setStroke()
      let path = NSBezierPath(rect: hover)
      path.setLineDash([5, 4], count: 2, phase: 0)
      path.lineWidth = 1.5
      path.stroke()
    }
    var labels: [CGRect] = []
    for (number, frame) in frames {
      let extent: CGFloat = 26
      guard bounds.width >= extent, bounds.height >= extent else { break }
      var box = CGRect(
        x: min(frame.minX + 6, bounds.maxX - extent),
        y: max(frame.maxY - extent - 6, bounds.minY), width: extent, height: extent)
      for _ in 0..<labels.count where labels.contains(where: { $0.intersects(box) }) {
        box.origin.x += extent + 3
        if box.maxX > bounds.maxX {
          box.origin.x = min(frame.minX + 6, bounds.maxX - extent)
          box.origin.y -= extent + 3
        }
      }
      guard bounds.contains(box) else { continue }
      labels.append(box)
      NSColor.systemMint.setFill()
      NSBezierPath(ovalIn: box).fill()
      let text = String(number) as NSString
      let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold),
        .foregroundColor: NSColor.black,
      ]
      let size = text.size(withAttributes: attributes)
      text.draw(
        at: CGPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2),
        withAttributes: attributes)
    }
    badge(selectionHint, x: bounds.midX, y: bounds.minY + 12, size: bounds.width < 520 ? 12 : 13)
  }

  private func badge(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat) {
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium), .foregroundColor: NSColor.labelColor,
    ]
    let label = text as NSString
    guard bounds.width > 36, bounds.height > 24 else { return }
    let extent = label.boundingRect(
      with: CGSize(width: bounds.width - 36, height: .greatestFiniteMagnitude),
      options: .usesLineFragmentOrigin, attributes: attributes
    ).size
    let width = min(bounds.width - 12, ceil(extent.width) + 24)
    let height = min(bounds.height - 12, ceil(extent.height) + 12)
    let box = CGRect(
      x: max(6, min(bounds.maxX - width - 6, x - width / 2)),
      y: max(6, min(y, bounds.maxY - height - 6)), width: width,
      height: height)
    NSColor.windowBackgroundColor.setFill()
    NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10).fill()
    label.draw(in: box.insetBy(dx: 12, dy: 6), withAttributes: attributes)
  }
}

// AppKit coordinates, in the same space as the selection. Keep the lower edge
// clear for incoming content when even the side gutters are too narrow.
func captureToolbarFrame(selection: CGRect, available: CGRect, size: CGSize) -> CGRect {
  let safe = available.insetBy(dx: 6, dy: 6)
  let gap: CGFloat = 10
  func frame(_ x: CGFloat, _ y: CGFloat) -> CGRect {
    CGRect(x: max(safe.minX, min(x, safe.maxX - size.width)),
           y: max(safe.minY, min(y, safe.maxY - size.height)), width: size.width, height: size.height)
  }
  let x = selection.midX - size.width / 2
  let below = selection.minY - gap - size.height
  if below >= safe.minY { return frame(x, below) }
  let above = selection.maxY + gap
  if above + size.height <= safe.maxY { return frame(x, above) }
  if selection.maxX + gap + size.width <= safe.maxX {
    return frame(selection.maxX + gap, selection.minY)
  }
  if selection.minX - gap - size.width >= safe.minX {
    return frame(selection.minX - gap - size.width, selection.minY)
  }
  return frame(x, selection.maxY - gap - size.height)
}

// Keep the hint next to the active target, outside the crop whenever possible.
func captureHintY(selection: CGRect, toolbar: CGRect?, dimensionsY: CGFloat, bounds: CGRect) -> CGFloat {
  let anchor = toolbar ?? selection
  let below = anchor.minY - 38
  let above = anchor.maxY + 8
  let preferAbove = toolbar != nil && anchor.minY >= selection.maxY
  let choices = (preferAbove ? [above, selection.minY - 40, below] : [below, selection.maxY + 48, above]) +
    [selection.minY - 40, selection.maxY + 10, selection.minY + 10, selection.maxY - 42]
  for y in choices where y >= bounds.minY + 6 && y + 30 <= bounds.maxY - 6 {
    if abs(y - dimensionsY) < 34 { continue }
    if let toolbar, y < toolbar.maxY + 4 && y + 34 > toolbar.minY { continue }
    return y
  }
  return max(bounds.minY + 6, min(bounds.maxY - 36, dimensionsY - 38))
}

func capturePaletteFrame(anchor: CGFloat, bar: CGRect, selection: CGRect, available: CGRect,
                         size: CGSize) -> CGRect {
  let safe = available.insetBy(dx: 6, dy: 6)
  let x = min(max(anchor - size.width / 2, max(safe.minX, bar.minX)), safe.maxX - size.width)
  let below = bar.minY - 5 - size.height
  let above = bar.maxY + 5
  let preferBelow = bar.midY < selection.midY
  let fitsAbove = above + size.height <= safe.maxY
  let y = below >= safe.minY && (preferBelow || !fitsAbove) ? below : above
  return CGRect(origin: CGPoint(x: x, y: y), size: size)
}
