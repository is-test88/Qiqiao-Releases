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

  func pixels(_ rect: CGRect) -> CGRect {
    let x = ((rect.minX - bounds.minX) * scale).rounded()
    let y = ((bounds.maxY - rect.maxY) * scale).rounded()
    return CGRect(x: x, y: y, width: ((rect.maxX - bounds.minX) * scale).rounded() - x,
                  height: ((bounds.maxY - rect.minY) * scale).rounded() - y)
  }

  func frame(_ pixels: CGRect) -> CGRect {
    CGRect(x: bounds.minX + pixels.minX / scale, y: bounds.maxY - pixels.maxY / scale,
           width: pixels.width / scale, height: pixels.height / scale)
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
      let handles = RegionGrid.handles(rect)
      let matches = handles.filter { $0.hit.contains(point) }
      func distance(_ h: Handle) -> CGFloat { hypot(point.x - h.point.x, point.y - h.point.y) }
      if let closest = matches.min(by: { distance($0) < distance($1) }) {
        return .resize(closest)
      }
      // A long edge can be grabbed between the dots, too. Keep the strip narrow
      // so drawing near an edge remains possible.
      if rect.width > 12, rect.height > 12, rect.insetBy(dx: -3, dy: -3).contains(point),
        let edge = handles.first(where: {
          ($0.x == 0 && abs($0.point.y - point.y) <= 2) ||
          ($0.y == 0 && abs($0.point.x - point.x) <= 2)
        }) {
        return .resize(edge)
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
  case copyAndSave

  var availableWhileCollecting: Bool {
    info.2 != nil || [.undo, .redo, .cancel, .annotate, .copy].contains(self)
  }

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
    case .mosaic: ("square.grid.3x3.fill", Ink.mosaic.toolTitle, .mosaic)
    case .redact: ("rectangle.fill", "实色遮挡", .redact)
    case .highlight: ("highlighter", "高亮", .highlight)
    case .label: ("character.cursor.ibeam", "文字", .label)
    case .number: ("1.circle", "编号", .number)
    case .undo: ("arrow.uturn.backward", "撤销", nil)
    case .redo: ("arrow.uturn.forward", "重做", nil)
    case .cancel: ("xmark", "取消截图", nil)
    case .scroll: ("arrow.down.to.line.compact", "长截图", nil)
    case .text: ("text.viewfinder", "提取文字", nil)
    case .qr: ("qrcode.viewfinder", "识别二维码", nil)
    case .eyedropper: ("eyedropper", "取色", nil)
    case .annotate: ("slider.horizontal.3", "继续编辑", nil)
    case .pin: ("pin", "置顶贴图", nil)
    case .save: ("square.and.arrow.down", "保存图片", nil)
    case .copy: ("doc.on.doc", "复制图片", nil)
    case .copyAndSave: ("square.and.arrow.down", "复制并保存", nil)
    }
  }

  func hint(collecting: Bool) -> String {
    if let ink = info.2, let key = Self.drawingKeys.first(where: { $0.value == self })?.key {
      return ink.toolHint(key: key)
    }
    switch self {
    case .undo: return "撤销（⌘Z）"
    case .redo: return "重做（⇧⌘Z）"
    case .cancel: return collecting ? "取消本张（Esc）。已收下的截图会保留" : "取消截图（Esc）"
    case .scroll: return "长截图（S）"
    case .text: return "提取文字（O）"
    case .qr: return "识别二维码（Q）"
    case .eyedropper: return "取色（I）。点按选区复制色值"
    case .annotate: return "继续编辑（⌘E）"
    case .pin: return "置顶贴图（T）"
    case .save: return "保存图片（⌘S）。按住 ⇧ 点按或按 ⌘↩ 复制并保存"
    case .copy: return collecting ? "回车收下本张，不更改剪贴板"
      : "复制图片（回车或 C）。按住 ⌥ 点按或按 ⌥↩ 保留选区"
    default: return info.1
    }
  }
}

private final class RegionWidthSegments: NSSegmentedControl {
  var kind: MarkWidthKind? {
    didSet {
      isHidden = kind == nil
      guard let kind, kind != oldValue else { return }
      setAccessibilityLabel(kind.rawValue)
      toolTip = kind.help
      for (index, weight) in MarkStyle.weights.enumerated() {
        setLabel(kind.label(weight), forSegment: index)
      }
    }
  }
  var onScroll: ((NSEvent) -> Bool)?
  override func scrollWheel(with event: NSEvent) {
    guard isEnabled, MarkWidthWheel.accepts(event, over: self), onScroll?(event) == true
    else { super.scrollWheel(with: event); return }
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
  var collecting = false
  // Capture the approved frame and its entire crop/redo state synchronously,
  // before any await or delayed capture can see a different selection.
  struct CopyRequest: Equatable {
    let rect: CGRect
    let scale: CGFloat?
    let index: Int?
    let history: MarkHistory
    let adjusted: Bool
    let frozen: Task<SelectionStill, Error>?
  }
  private var copyRequest: CopyRequest {
    CopyRequest(rect: rect, scale: outputScale, index: snappedIndex, history: history,
                adjusted: requiresCrop, frozen: stillTask)
  }
  var copyInPlace: ((CopyRequest) async throws -> Data)?
  var didCopyInPlace: ((Int) -> Void)?
  private(set) var copyTask: Task<Void, Never>?
  private var hidingTools = false {
    didSet {
      guard hidingTools != oldValue else { return }
      positionToolbar()
      needsDisplay = true
    }
  }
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
  private(set) var tool: Ink? {
    didSet { if tool != oldValue { wheel = MarkWidthWheel() } }
  }
  private var history = MarkHistory()
  private var stroke: MarkStroke?
  private var polyline = PolylineDraft()
  private var linePointer: CGPoint?
  private var lineConstrained = false
  private var addingVertex = false
  private var focusedMark: Int? {
    didSet { if focusedMark != oldValue { wheel = MarkWidthWheel() } }
  }
  private let palette = NSStackView()
  private var activeInk: Ink? { focusedMark.map { marks[$0].ink } ?? tool }
  private let styleKey = "capture.styles.v1"
  private func defaultStyle(_ ink: Ink) -> MarkStyle {
    MarkStyle.load(ink, from: UserDefaults.standard.data(forKey: styleKey) ?? Data())
  }
  private let widths = RegionWidthSegments(labels: MarkStyle.weights.map(MarkWidthKind.stroke.label),
    trackingMode: .selectOne, target: nil, action: nil)
  private var wheel = MarkWidthWheel()
  private let levels = MarkStyle.weights
  private var canvasSize: CGSize { CGSize(width: rect.width * grid.scale, height: rect.height * grid.scale) }

  private func prepare(_ mark: inout Mark) {
    mark.style = defaultStyle(mark.ink)
    mark.strokeReference = max(3 * grid.scale, Mark.baseThickness(canvasSize))
  }

  private func updateStyle(_ edit: (inout MarkStyle) -> Void) {
    guard let ink = activeInk, ink.allowsStyle, stroke == nil, field == nil else { return }
    if let i = focusedMark {
      history.change { edit(&$0[i].style) }
    } else if polyline.active {
      polyline.updateStyle(edit)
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
    wheel = MarkWidthWheel()
    guard levels.indices.contains(sender.selectedSegment) else { return }
    updateStyle { $0.weight = levels[sender.selectedSegment] }
  }

  private func scrollWidth(_ event: NSEvent) -> Bool {
    guard let ink = activeInk, field == nil, ink.widthKind != nil
    else { wheel = MarkWidthWheel(); return false }
    let style = focusedMark.map { marks[$0].style } ?? polyline.mark?.style ?? defaultStyle(ink)
    if let next = wheel.adjust(style, event: event) {
      updateStyle { $0 = next }
    }
    return true
  }

  @objc private func chooseColor(_ sender: NSButton) {
    updateStyle { $0.pigment = Pigment.allCases[sender.tag] }
  }

  private var field: NSTextField?
  private var captionPoint = CGPoint.zero
  var marks: [Mark] { history.marks }
  var selectionHistory: MarkHistory { history }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if let window {
      NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
    }
    super.viewWillMove(toWindow: newWindow)
    if let newWindow {
      NotificationCenter.default.addObserver(self, selector: #selector(releaseEditingInput),
        name: NSWindow.didResignKeyNotification, object: newWindow)
    } else {
      frozenOverlay?.detach()
      cancelCopy()
      hidingTools = false
    }
  }

  @objc private func releaseEditingInput() {
    wheel = MarkWidthWheel()
    hidingTools = false
    // A mouse-up can arrive after we regain focus, or never arrive. The
    // non-editing long-capture overlay also confirms on mouse-up.
    pendingWindow = nil
    clickIndex = nil
    cancelSelectionDrag()
    guard stroke != nil || addingVertex || linePointer != nil else { return }
    stroke = nil
    addingVertex = false
    linePointer = nil
    needsDisplay = true
  }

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
    let actions = RegionAction.allCases.filter {
      $0 != .copyAndSave && (!collecting || $0.availableWhileCollecting)
    }
    let side = min(32, floor((bounds.width - 90) / CGFloat(actions.count)))
    // Keep destructive exit away from the undo/redo pair. Tags stay stable.
    for choice in [.cancel] + actions.filter({ $0 != .cancel }) {
      if [.box, .undo, .scroll, .save].contains(choice) || (collecting && choice == .annotate) {
        let line = NSBox()
        line.boxType = .separator
        line.heightAnchor.constraint(equalToConstant: 18).isActive = true
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        bar.addArrangedSubview(line)
      }
      let symbol = collecting && choice == .copy ? "checkmark" : choice.info.0
      let label = collecting && choice == .copy ? "收下本张"
        : collecting && choice == .cancel ? "取消本张" : choice.info.1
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
      button.hint = choice.hint(collecting: collecting)
      button.onHover = { [weak self] button, entered in self?.updateButtonHint(button, entered: entered) }
      button.setAccessibilityHelp(button.hint)
      button.setAccessibilityLabel(label)
      bar.addArrangedSubview(button)
    }
    widths.target = self
    widths.action = #selector(changeWidth(_:))
    widths.controlSize = .small
    widths.refusesFirstResponder = true
    widths.onScroll = { [weak self] in self?.scrollWidth($0) ?? false }
    // Once attached, AppKit translates the frame into required constraints.
    // Size both stacks while detached so the initial zero frame never
    // conflicts with the fixed-size buttons, even for a hidden palette.
    bar.setFrameSize(bar.fittingSize)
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
    palette.setFrameSize(palette.fittingSize)
    addSubview(palette)
    toolbar = bar
    return bar
  }

  private(set) var scrollNotice: String?
  private var scrollSizeRestriction: String? {
    // Region handoff aligns the source on the editing grid (ShotArea), but
    // LongCapture starts a new stream on this display. A spanning window can
    // have a denser grid. Truncate fractional pixels exactly as SCK is given.
    let size: CGSize
    if editingEnabled {
      guard let geometry = try? ShotGeometry(selection: rect, display: bounds.size, scale: grid.scale)
      else { return "请调整截图范围" }
      size = geometry.source.size
    } else {
      size = rect.size
    }
    let width = (size.width * pixelScale).rounded(.towardZero)
    let height = (size.height * pixelScale).rounded(.towardZero)
    guard min(width, height) >= CGFloat(ScanLines.minimumPixels) else { return "请扩大截图范围" }
    guard height <= CGFloat(ScanLines.maximumHeight) else { return "请缩小截图高度" }
    return nil
  }
  private var scrollRestriction: String? {
    if let scrollSizeRestriction { return scrollSizeRestriction }
    if !marks.isEmpty || field != nil { return "长截图完成后可重新标注" }
    return nil
  }

  private lazy var clearForScroll = NSButton(title: "清除标注并开始长截图", target: self, action: #selector(confirmScroll))

  @objc private func confirmScroll() {
    guard clearForScroll.superview != nil, !marks.isEmpty, valid, stroke == nil, drag == nil else { return }
    if let reason = scrollSizeRestriction {
      positionToolbar()
      scrollNotice = reason
      needsDisplay = true
      return
    }
    focusedMark = nil
    history.change { $0.removeAll() }
    positionToolbar()
    performSelection(.scroll)
  }

  private func positionToolbar() {
    clearForScroll.removeFromSuperview()
    scrollNotice = nil
    guard action != nil, valid, drag == nil, !choosingWindows, !hidingTools else {
      hoveredButton = nil
      toolbar?.isHidden = true
      palette.isHidden = true
      return
    }
    let bar = toolbar ?? buildBar()
    for case let button as RegionButton in bar.arrangedSubviews {
      guard let choice = RegionAction(rawValue: button.tag) else { continue }
      switch choice {
      case .scroll:
        button.hint = scrollRestriction.map { "长截图（S）。" + $0 } ?? choice.hint(collecting: collecting)
        button.setAccessibilityHelp(button.hint)
      case .undo:
        button.isEnabled = polyline.active || history.canUndo
        button.hint = polyline.active ? "撤回上一个节点（退格或 ⌘Z）" : choice.hint(collecting: collecting)
        button.setAccessibilityHelp(button.hint)
      case .redo: button.isEnabled = !polyline.active && history.canRedo
      default: break
      }
      let active = pickingColor ? choice == .eyedropper : activeInk != nil && choice.info.2 == activeInk
      let accent = NSColor(srgbRed: 0.79, green: 0.24, blue: 0.052, alpha: 1)
      button.layer?.backgroundColor = choice == .copy ? accent.cgColor :
        active ? accent.withAlphaComponent(0.14).cgColor : nil
      button.contentTintColor = choice == .copy ? .white :
        active ? accent : .labelColor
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
    let style = focusedMark.map { marks[$0].style } ?? polyline.mark?.style ?? defaultStyle(ink)
    widths.kind = ink.widthKind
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
    guard let choice = RegionAction(rawValue: sender.tag) else { return }
    let flags = NSApp.currentEvent?.modifierFlags ?? []
    performSelection(choice == .save && flags.contains(.shift) ? .copyAndSave : choice,
                     keepEditing: choice == .copy && flags.contains(.option))
  }

  private func cancelCopy() {
    copyTask?.cancel()
    copyTask = nil
  }

  private func copyKeepingSelection() {
    guard copyTask == nil else { return }
    guard let copyInPlace else {
      colorFeedback = "当前画面无法连续复制，可按回车复制并结束"
      needsDisplay = true
      return
    }
    let clipboard = ShotClipboard(colorBoard())
    let captured = copyRequest
    colorFeedback = "正在复制…"
    needsDisplay = true
    copyTask = Task { [weak self] in
      defer {
        if !Task.isCancelled {
          self?.copyTask = nil
          self?.needsDisplay = true
        }
      }
      do {
        let data = try await copyInPlace(captured)
        guard let self, !Task.isCancelled else { return }
        guard copyRequest == captured, stroke == nil, drag == nil else {
          colorFeedback = "选区或标注已更新，请重新复制"
          return
        }
        switch clipboard.commit(data, didWrite: didCopyInPlace) {
        case .copied:
          colorFeedback = "已复制，可继续标注"
        case .changed: colorFeedback = "剪贴板已有新内容，未覆盖"
        case .failed: colorFeedback = "复制失败，可重试"
        }
      } catch {
        if !Task.isCancelled { self?.colorFeedback = "无法合成截图，选区已保留" }
      }
    }
  }

  private func performSelection(_ choice: RegionAction, keepEditing: Bool = false) {
    guard !collecting || choice.availableWhileCollecting else { return }
    if choice == .cancel { cancelCopy(); cancelled?(); return }
    guard valid, drag == nil, stroke == nil else { return }
    if polyline.active {
      if choice == .undo { undoVertex(); return }
      if choice == .redo { return }
      finishLine()
      if choice == .line { return }
    }
    finishCaption()
    colorFeedback = nil
    if choice == .copy && keepEditing && !collecting {
      copyKeepingSelection()
      return
    }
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
      if !deselect { prepareToAnnotate() }
      window?.makeFirstResponder(self)
      window?.invalidateCursorRects(for: self)
    } else if choice == .undo || choice == .redo {
      focusedMark = nil
      if choice == .undo { history.undo() } else { history.redo() }
      if let frame = history.frameRect, grid.pixels(rect) != frame { rect = grid.frame(frame) }
    } else {
      if choice == .scroll, let reason = scrollRestriction {
        scrollNotice = reason
        if !marks.isEmpty, let bar = toolbar, let anchor = bar.arrangedSubviews.compactMap({ $0 as? NSButton })
          .first(where: { $0.tag == RegionAction.scroll.rawValue }), scrollSizeRestriction == nil {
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
      cancelCopy()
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

  private func pixelPoint(_ point: CGPoint) -> CGPoint {
    CGPoint(x: (point.x - rect.minX) * grid.scale, y: (rect.maxY - point.y) * grid.scale)
  }

  private func startMark(_ ink: Ink, at point: CGPoint) {
    let start = unit(point)
    if ink == .label {
      captionPoint = start
      let input = NSTextField(frame: CGRect(x: min(point.x, bounds.maxX - 224),
        y: max(0, point.y - 24), width: 220, height: 28))
      input.placeholderString = "输入文字"
      input.setAccessibilityLabel("标注文字")
      input.target = self
      input.action = #selector(finishCaption)
      field = input
      addSubview(input)
      window?.makeFirstResponder(input)
      positionToolbar()
      updateAccessibility()
      needsDisplay = true
      return
    }
    var mark = Mark(ink: ink, points: [start])
    prepare(&mark)
    if ink == .number { mark.caption = Mark.nextNumber(marks) }
    stroke = MarkStroke(mark, at: pixelPoint(point), pixelsPerPoint: grid.scale)
    needsDisplay = true
  }

  private var previewLine: Mark? {
    guard let linePointer else { return polyline.mark }
    return polyline.preview(to: unit(linePointer), size: canvasSize, constrained: lineConstrained)
  }

  private func undoVertex() {
    polyline.undoVertex()
    if !polyline.active { linePointer = nil }
    positionToolbar()
    updateAccessibility()
    needsDisplay = true
  }

  private func finishLine() {
    if let mark = polyline.finish() {
      history.change { $0.append(mark) }
      focusedMark = marks.count - 1
    }
    linePointer = nil
    addingVertex = false
    positionToolbar()
    updateAccessibility()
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

  private var markPreview: RegionMarkPreview {
    var shown = marks
    if let drag, case .resize = drag.gesture, drag.rect != rect {
      let from = grid.pixels(drag.rect), to = grid.pixels(rect)
      shown = shown.map { $0.reframed(from: from, to: to) }
    }
    if let stroke {
      if stroke.moving, !stroke.duplicate, let i = focusedMark { shown[i] = stroke.live }
      else if !stroke.duplicate || !stroke.clicked { shown.append(stroke.live) }
    }
    if let line = previewLine { shown.append(line) }
    var source: CGImage?
    if shown.contains(where: { $0.ink == .mosaic }), let display = stillDisplay,
      let still, let area = try? ShotArea(rect, on: display, pixelScale: outputScale) {
      source = try? still.crop(area)
    }
    let focus = hidingTools ? nil : focusedMark.map { stroke?.live ?? shown[$0] }
    return RegionMarkPreview(marks: shown, source: source, focus: focus,
                             draft: hidingTools ? nil : polyline.mark)
  }

  private func drawMarks() {
    guard !marks.isEmpty || stroke != nil || polyline.active,
      let c = NSGraphicsContext.current?.cgContext else { return }
    c.saveGState()
    defer { c.restoreGState() }
    c.clip(to: rect)
    c.translateBy(x: rect.minX, y: rect.maxY)
    c.scaleBy(x: 1 / grid.scale, y: -1 / grid.scale)
    let size = CGSize(width: rect.width * grid.scale, height: rect.height * grid.scale)
    let preview = markPreview
    Mark.drawAnnotations(preview.marks, in: c, size: size, source: preview.source)
    preview.focus?.drawHandles(c, size: size, unit: grid.scale)
    if let line = preview.draft {
      if line.points.count > 1 { line.drawHandles(c, size: size, unit: grid.scale) }
      else if let first = line.points.first {
        c.setFillColor(line.pigment.color)
        c.fillEllipse(in: CGRect(x: first.x * size.width, y: first.y * size.height, width: 0, height: 0)
          .insetBy(dx: -3 * grid.scale, dy: -3 * grid.scale))
      }
    }
  }

  private func handleCommand(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .control, .shift, .option])
    guard !flags.contains(.control), editingEnabled, valid,
      field == nil, !(window?.firstResponder is NSTextView), !choosingWindows,
      pendingWindow == nil, drag == nil, stroke == nil else { return false }
    if (event.keyCode == 36 || event.keyCode == 76), action != nil, !reselecting, !collecting,
      flags == .command || flags == .option {
      if !event.isARepeat {
        performSelection(flags == .command ? .copyAndSave : .copy, keepEditing: flags == .option)
      }
      return true
    }
    guard flags.contains(.command), !flags.contains(.option) else { return false }
    if let edge = CropEdge(rawValue: event.keyCode),
      fixedPixels == nil, !pickingColor, !polyline.active {
      beginReframe()
      let pixels = edge.adjusted(grid.pixels(rect), within: grid.pixels(cropBounds),
                                 shrinking: flags.contains(.shift))
      if min(pixels.width, pixels.height) >= minimumEdge * grid.scale {
        adjustRect(grid.frame(pixels))
      }
      return true
    }
    guard action != nil, !reselecting else { return false }
    switch event.charactersIgnoringModifiers?.lowercased() {
    case "z":
      performSelection(flags.contains(.shift) ? .redo : .undo)
    case "e" where flags == .command:
      if !event.isARepeat { performSelection(.annotate) }
    case "s" where !collecting && flags == .command:
      if !event.isARepeat { performSelection(.save) }
    case "c" where flags == .command && !collecting:
      if !event.isARepeat { performSelection(.copy) }
    default: return false
    }
    return true
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    handleCommand(event) || super.performKeyEquivalent(with: event)
  }

  var minimum: CGFloat = CGFloat(ScanLines.minimumPixels)
  private var selectingLongCapture = false
  func configureLongCapture(scale: CGFloat) {
    selectingLongCapture = true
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
    editingEnabled && !reselecting && !collecting && fixedPixels == nil && toggleWindow != nil && rect.isEmpty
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
        : valid ? dimensions(of: rect) : hover.map { "窗口尺寸 " + dimensions(of: $0) } ?? "尚未选取")
  }

  func configureCapture(
    on display: ShotDisplay, previous area: ShotArea?, options: ShotOptions, reselect: Bool,
    pickWindow: @escaping () -> Void
  ) {
    editingEnabled = true
    frozenOverlay = RegionFrozenOverlay()
    wantsLayer = true
    pixelScale = display.scale
    minimum = 1 / display.scale
    previous = area?.previous(on: display)
    fixedPixels = reselect ? nil : options.preset.pixels
    windowPicker = reselect || collecting ? nil : pickWindow
    reselecting = reselect
    updateAccessibility()
    guard reselect else { return }
    if let previous, bounds.contains(previous) { rect = grid.aligned(previous) }
  }

  var pixelScale: CGFloat = 1
  var previous: CGRect?
  var suggestions: [CGRect] = []
  var fixedPixels: CGSize?
  var plannedWindowScale: ((Int) -> CGFloat?)?
  private var pendingScale: CGFloat?
  var freeze: ((Int?) async throws -> SelectionStill)?
  // Leave plain delayed captures alone. On the first annotation, read the
  // final timed frame before allowing ink or redaction on the selection.
  var delayedFrame: ((Int?) async throws -> SelectionStill)?
  private func prepareToAnnotate() {
    guard stillTask == nil, let delayedFrame else { return }
    freeze = delayedFrame
    defer { freeze = nil }
    freezeSelection()
  }
  var freezeFailed: ((Error) -> Void)?
  var stillTask: Task<SelectionStill, Error>?
  private var still: SelectionStill?
  // The screen as it was at the hotkey. It is read before this panel takes
  // the pointer or key focus, so a tooltip or hover card that was showing is
  // part of it, and every later region of this session is cropped from it.
  private var opening: SelectionStill?
  private var frozenOverlay: RegionFrozenOverlay?
  private var openingTask: Task<SelectionStill, Error>?
  /// True while the opening frame is being read and the panel must stay inert.
  private(set) var awaitsOpeningFrame = false
  /// The panel may take the pointer and key focus from now on.
  var openingFrameRead: (() -> Void)?

  func takeStillTask() -> Task<SelectionStill, Error>? {
    let task = stillTask
    if task == openingTask { openingTask = nil }
    stillTask = nil
    return task
  }

  func discardStill(keepOpening: Bool = true) {
    cancelCopy()
    if stillTask != openingTask { stillTask?.cancel() }
    stillTask = nil
    pickingColor = false
    colorFeedback = nil
    still = nil
    if !keepOpening {
      openingTask?.cancel()
      openingTask = nil
      opening = nil
      frozenOverlay?.detach()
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
        if self?.snappedIndex == nil { self?.still = frame }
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
    if let openingTask, snappedIndex == nil {
      guard stillTask != openingTask else { return }
      still = opening
      stillTask = openingTask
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
        self?.colorFeedback = nil
        self?.needsDisplay = true
        return frame
      } catch {
        if !Task.isCancelled { self?.freezeFailed?(error) }
        throw error
      }
    }
  }
  var stillDisplay: ShotDisplay?
  private(set) var snappedIndex: Int? {
    didSet {
      // A quick mark can precede the asynchronous window frame. Use its
      // planned density from the first event so undo never changes units.
      pendingScale = snappedIndex.flatMap { plannedWindowScale?($0) }
    }
  }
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
  private var hoveringEdge = false {
    didSet {
      guard oldValue != hoveringEdge else { return }
      if lastHintBox.isEmpty { needsDisplay = true }
      else { setNeedsDisplay(lastHintBox.insetBy(dx: -2, dy: -2)) }
    }
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking {
      removeTrackingArea(tracking)
      self.tracking = nil
    }
    guard editingEnabled, action != nil || ((!suggestions.isEmpty || !windowTargets.isEmpty) && fixedPixels == nil) else {
      return
    }
    let area = NSTrackingArea(
      rect: .zero,
      options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect], owner: self)
    tracking = area
    addTrackingArea(area)
  }
  override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
  override func mouseExited(with event: NSEvent) {
    wheel = MarkWidthWheel()
    hover = nil
    hoveringEdge = false
  }
  override func mouseMoved(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    if showsResizeHandles, case .resize = RegionGrid.Gesture.hit(point, in: rect) {
      hoveringEdge = true
    } else { hoveringEdge = false }
    if polyline.active {
      linePointer = point
      lineConstrained = event.modifierFlags.contains(.shift)
      needsDisplay = true
    } else {
      updateHover(at: point, flags: event.modifierFlags)
    }
  }

  override func scrollWheel(with event: NSEvent) {
    // Unhandled scrolls, including those forwarded by the width control,
    // must not contribute partial trackpad movement to a future adjustment.
    wheel = MarkWidthWheel()
    super.scrollWheel(with: event)
  }

  override func flagsChanged(with event: NSEvent) {
    let constrained = event.modifierFlags.contains(.shift)
    if let point = stroke?.point {
      stroke?.update(point, size: canvasSize, constrained: constrained)
      needsDisplay = true
    } else if polyline.active {
      lineConstrained = constrained
      needsDisplay = true
    } else {
      super.flagsChanged(with: event)
    }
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
  // WindowShotPlan composites a window spanning displays at the highest
  // participating scale. Its crop, drawing and hit testing use one pixel grid.
  var outputScale: CGFloat? {
    guard snappedIndex != nil, !previewingDesktop else { return nil }
    guard let still else { return pendingScale }
    return still.window ? still.scale : nil
  }
  private var grid: RegionGrid { RegionGrid(bounds: bounds, scale: outputScale ?? pixelScale) }
  private var minimumEdge: CGFloat { outputScale.map { 1 / $0 } ?? minimum }
  // A snapped window may contain parts occluded on the desktop. After marking it
  // we must never replace it with a different picture just because an edge moved.
  private var windowCrop: CGRect?
  private var cropBounds: CGRect { previewingDesktop ? bounds : windowCrop ?? bounds }
  var requiresCrop: Bool { windowCrop != nil && windowCrop != rect }

  private func beginReframe(resizing: Bool = true) {
    if windowCrop == nil, snappedIndex != nil, stillTask != nil || plannedWindowScale != nil,
      still?.window != false, resizing || !marks.isEmpty || history.canUndo || history.canRedo {
      windowCrop = rect
    }
    focusedMark = nil
    colorFeedback = nil
  }

  private func commitReframe(from old: CGRect) {
    guard old != rect, !old.isEmpty, valid, action != nil else { return }
    history.reframe(from: grid.pixels(old), to: grid.pixels(rect))
    positionToolbar()
    updateAccessibility()
    needsDisplay = true
  }

  private func adjustRect(_ frame: CGRect) {
    guard rect != frame else { return }
    let old = rect
    let source = snappedIndex
    rect = frame
    // Full display and previous-region shortcuts can leave a snapped window.
    // Its occluded pixels are absent from the desktop, so never put a bare
    // window rectangle on the new desktop frame's undo stack.
    if source != snappedIndex { return }
    commitReframe(from: old)
  }

  // Until mouse-up, only the preview may change. In particular a window
  // capture can finish while the pointer is drawing a replacement region.
  // Keep that task, its original density and the entire undo chain intact.
  private struct SelectionDrag {
    let gesture: RegionGrid.Gesture
    let rect: CGRect
    let start: CGPoint
    let crop: CGRect?
    let focus: Int?
    var preview: CGRect
  }
  private var drag: SelectionDrag?
  private var committedRect = CGRect.zero
  var rect: CGRect {
    get { drag?.preview ?? committedRect }
    set { commitSelection(newValue) }
  }
  private var previewingDesktop: Bool {
    guard let drag else { return false }
    switch drag.gesture {
    case .create: return true
    case .move: return snappedIndex != nil && windowCrop == nil && drag.preview != committedRect
    case .resize: return false
    }
  }
  private var displayedStill: SelectionStill? { previewingDesktop ? opening : still }

  private func beginSelectionDrag(_ gesture: RegionGrid.Gesture, from frame: CGRect, at point: CGPoint) {
    drag = SelectionDrag(gesture: gesture, rect: frame, start: point, crop: windowCrop,
                         focus: focusedMark, preview: frame)
    switch gesture {
    case .create: drag?.preview = .zero
    case .resize: beginReframe()
    // A mask can be absent from the canvas and still be on the redo stack.
    // Use the same source boundary as the arrow keys before the first delta.
    case .move: beginReframe(resizing: false)
    }
    refreshSelection()
  }

  private func cancelSelectionDrag() {
    guard let drag else { return }
    windowCrop = drag.crop
    focusedMark = drag.focus
    self.drag = nil
    clickIndex = nil
    hover = nil
    refreshSelection()
  }

  private func commitSelection(_ frame: CGRect, replacing: Bool = false, snap: Int? = nil) {
    let old = committedRect
    committedRect = frame
    drag = nil
    if old != frame || replacing {
      if replacing || frame.isEmpty || windowCrop?.contains(frame) != true {
        if replacing || snappedIndex != nil || frame.isEmpty {
          discardStill()
          history = MarkHistory()
          focusedMark = nil
          polyline.cancel()
        }
        windowCrop = nil
        snappedIndex = snap
      }
      freezeSelection()
    }
    refreshSelection()
    if editingEnabled && old.isEmpty && valid { beganSelection?() }
  }

  private func refreshSelection() {
    needsDisplay = true
    guard editingEnabled else { return }
    positionToolbar()
    window?.invalidateCursorRects(for: self)
    updateAccessibility()
  }
  private var valid: Bool {
    !rect.isEmpty && rect.width >= minimumEdge && rect.height >= minimumEdge && bounds.contains(rect)
      && (!selectingLongCapture || editingEnabled || scrollSizeRestriction == nil)
  }
  private var showsResizeHandles: Bool {
    valid && fixedPixels == nil && !pickingColor && !polyline.active
      && (tool == nil || !marks.isEmpty || history.hasCropHistory)
  }
  private func dimensions(of rect: CGRect) -> String {
    "\(Int((rect.width * grid.scale).rounded())) × \(Int((rect.height * grid.scale).rounded())) 像素"
  }
  override var acceptsFirstResponder: Bool { editingEnabled }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func resetCursorRects() {
    addCursorRect(bounds, cursor: .crosshair)
    guard editingEnabled, valid else { return }
    if pickingColor || polyline.active { return }
    if tool == nil && marks.isEmpty && rect != bounds { addCursorRect(rect, cursor: .openHand) }
    guard fixedPixels == nil else { return }
    for h in RegionGrid.handles(rect) {
      addCursorRect(
        h.hit.intersection(bounds),
        cursor: .frameResize(position: h.cursor, directions: [.inward, .outward]))
    }
  }
  override func mouseDown(with event: NSEvent) {
    wheel = MarkWidthWheel()
    let point = convert(event.locationInWindow, from: nil)
    hoveringEdge = false
    colorFeedback = nil
    if pickingColor {
      guard rect.contains(point) else { return }
      defer { needsDisplay = true }
      guard let display = stillDisplay, let still, let area = try? ShotArea(rect, on: display, pixelScale: outputScale),
        let image = try? still.crop(area),
        let color = EditorColor.sample(image, at: CGPoint(x: point.x - rect.minX, y: rect.maxY - point.y),
          in: rect.size, marks: marks)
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
    if polyline.active {
      addingVertex = rect.contains(point)
      if addingVertex { mouseMoved(with: event) }
      return
    }
    if editingEnabled, valid, fixedPixels == nil, showsResizeHandles || !rect.contains(point),
      case .resize(let handle) = RegionGrid.Gesture.hit(point, in: rect) {
      beginSelectionDrag(.resize(handle), from: rect, at: point)
      return
    }
    if valid, !marks.isEmpty {
      let location = pixelPoint(point)
      let handle = focusedMark.flatMap { marks[$0].handle(at: location, size: canvasSize, radius: 8 * grid.scale) }
      let hit = handle != nil ? focusedMark : history.selection(at: location, size: canvasSize, tolerance: 5 * grid.scale)
      let duplicate = event.modifierFlags.contains(.option)
      focusedMark = nil
      if let i = hit, handle != nil || (rect.contains(point) && (duplicate || tool?.isCover != true)) {
        focusedMark = i
        var seed = marks[i]
        if duplicate && seed.ink == .number { seed.caption = Mark.nextNumber(marks) }
        stroke = MarkStroke(seed, at: location, pixelsPerPoint: grid.scale, moving: true,
                            duplicate: duplicate, handle: handle)
        positionToolbar()
        needsDisplay = true
        return
      }
      positionToolbar()
      needsDisplay = true
    }
    if collecting && valid && event.clickCount == 2 && rect.contains(point) && tool == nil {
      performSelection(.copy)
      return
    }
    if let tool, valid, rect.contains(point) {
      prepareToAnnotate()
      if stillTask != nil && still == nil {
        colorFeedback = "正在读取画面，完成后可标注"
        needsDisplay = true
        return
      }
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
      guard let frame = valid && rect.contains(point) ? rect : grid.fixed(fixedPixels, at: point)
      else { return }
      beginSelectionDrag(.move, from: frame, at: point)
      return
    }
    var gesture: RegionGrid.Gesture = editingEnabled && valid ? .hit(point, in: rect) : .create
    // A full display cannot be moved. Allow drawing a smaller area immediately.
    if case .move = gesture, rect == bounds, event.clickCount < 2, allowsFreshSelection { gesture = .create }
    beginSelectionDrag(gesture, from: rect, at: point)
    if case .create = gesture {
      if editingEnabled && fixedPixels == nil {
        clickIndex = suggestions.firstIndex { $0.contains(point) }
        if let clickIndex { hover = grid.aligned(suggestions[clickIndex]) }
      }
    }
  }
  override func mouseDragged(with event: NSEvent) {
    if addingVertex { mouseMoved(with: event); return }
    if stroke != nil {
      let location = pixelPoint(convert(event.locationInWindow, from: nil))
      stroke?.update(location, size: canvasSize, constrained: event.modifierFlags.contains(.shift))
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
    let preview = RegionGrid(bounds: cropBounds, scale: grid.scale).drag(
      drag.gesture, original: drag.rect, start: drag.start, end: end, minimum: minimumEdge)
    self.drag?.preview = preview
    refreshSelection()
  }
  override func mouseUp(with event: NSEvent) {
    if addingVertex {
      addingVertex = false
      mouseMoved(with: event)
      if event.clickCount >= 2 { finishLine(); return }
      if let end = previewLine?.points.last { polyline.add(Mark(ink: .line, points: [end])) }
      linePointer = nil
      needsDisplay = true
      return
    }
    if stroke != nil {
      mouseDragged(with: event)
      guard let finished = stroke else { return }
      stroke = nil
      let mark = finished.live
      if finished.moving, let index = focusedMark {
        if finished.duplicate {
          if !finished.clicked, mark.points != marks[index].points {
            history.change { $0.append(mark) }
            focusedMark = marks.count - 1
          }
        } else { history.change { $0[index] = mark } }
      } else if mark.ink == .line && finished.clicked {
        polyline.add(finished.source)
        linePointer = nil
      } else if mark.ink == .number || mark.points.count > 1 {
        history.change { $0.append(mark) }
        focusedMark = marks.count - 1
      }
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
    if let index = clickIndex {
      clickIndex = nil
      hover = nil
      commitSelection(grid.aligned(suggestions[index]), replacing: true, snap: index)
      return
    }
    guard !editingEnabled || valid else { cancelSelectionDrag(); return }
    let before = committedRect
    if case .create = origin.gesture { commitSelection(rect, replacing: true) }
    else { commitSelection(rect) }
    switch origin.gesture {
    case .resize: commitReframe(from: before)
    case .move where origin.rect != before || history.canUndo || history.canRedo: commitReframe(from: before)
    default: break
    }
    updateAccessibility()
    if !editingEnabled
      || (event.clickCount == 2 && origin.rect.contains(origin.start) && rect == origin.rect)
    {
      confirm()
    }
  }

  private func confirm() {
    guard valid, drag == nil, stroke == nil else { return }
    if collecting { performSelection(.copy); return }
    finishCaption()
    cancelCopy()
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

  // Escape can arrive via a Carbon hotkey before the field editor or the
  // view receives a key event. Consume only the innermost editing gesture.
  func handleLocalEscape() -> Bool {
    if let input = field {
      if let editor = input.currentEditor() as? NSTextView, editor.hasMarkedText() {
        editor.inputContext?.discardMarkedText()
        return true
      }
      field = nil
      input.removeFromSuperview()
      window?.makeFirstResponder(self)
    } else if pickingColor {
      performSelection(.eyedropper)
    } else if polyline.active {
      polyline.cancel()
      finishLine()
    } else if stroke != nil {
      stroke = nil
    } else if drag != nil && !committedRect.isEmpty {
      cancelSelectionDrag()
    } else { return false }
    positionToolbar()
    updateAccessibility()
    needsDisplay = true
    return true
  }

  override func cancelOperation(_ sender: Any?) {
    if handleLocalEscape() { return }
    if editingEnabled, let cancelled {
      drag = nil
      pendingWindow = nil
      cancelCopy()
      cancelled()
    } else {
      super.cancelOperation(sender)
    }
  }
  override func keyUp(with event: NSEvent) {
    if event.keyCode == 49 && hidingTools { hidingTools = false; return }
    super.keyUp(with: event)
  }

  override func keyDown(with event: NSEvent) {
    wheel = MarkWidthWheel()
    if event.keyCode == 53 {
      if handleLocalEscape() { return }
      if let cancelled { cancelCopy(); cancelled(); return }
      super.keyDown(with: event)
      return
    }
    if field != nil || window?.firstResponder is NSTextView {
      if (event.keyCode == 36 || event.keyCode == 76), field?.currentEditor() == nil { finishCaption() }
      return
    }
    if handleCommand(event) { return }
    guard editingEnabled, event.modifierFlags.intersection([.command, .control, .option]).isEmpty
    else {
      super.keyDown(with: event)
      return
    }
    // Shift-Space belongs to the input source. Neither temporary hiding
    // nor the unmarked window picker should receive that combination.
    if event.keyCode == 49, event.modifierFlags.contains(.shift) || pickingColor {
      super.keyDown(with: event)
      return
    }
    if event.keyCode == 49, action != nil, valid, !choosingWindows,
      tool != nil || !marks.isEmpty || polyline.active {
      if !event.isARepeat { hidingTools = true }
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
      if polyline.active { finishLine() }
      else if action != nil && !reselecting { performSelection(.copy) }
      else { confirm() }
    case 51, 117:
      if polyline.active { undoVertex() }
      else if let index = focusedMark {
        focusedMark = nil
        history.change { $0.remove(at: index) }
        positionToolbar()
        updateAccessibility()
        needsDisplay = true
      }
    case 49:
      if !collecting && !event.isARepeat { windowPicker?() }
    case 123...126 where valid && !polyline.active && !pickingColor:
      let dx: CGFloat = event.keyCode == 123 ? -step : event.keyCode == 124 ? step : 0
      let dy: CGFloat = event.keyCode == 125 ? -step : event.keyCode == 126 ? step : 0
      if let index = focusedMark {
        let delta = CGSize(width: dx * grid.scale, height: -dy * grid.scale)
        history.change { $0[index] = $0[index].shifted(delta, size: canvasSize) }
        positionToolbar()
        needsDisplay = true
      } else {
        beginReframe(resizing: false)
        let scale = windowCrop == nil ? pixelScale : grid.scale
        let moveGrid = RegionGrid(bounds: cropBounds, scale: scale)
        adjustRect(moveGrid.move(rect, x: dx * grid.scale / scale, y: dy * grid.scale / scale))
      }
    default:
      switch event.charactersIgnoringModifiers?.lowercased() {
      case "c" where action != nil && !collecting: performSelection(.copy)
      case "o" where action != nil: performSelection(.text)
      case "i" where action != nil: performSelection(.eyedropper)
      case "q" where action != nil: performSelection(.qr)
      case "t" where action != nil: performSelection(.pin)
      case "s" where action != nil: performSelection(.scroll)
      case "f" where allowsFreshSelection:
        fixedPixels = nil
        hover = nil
        adjustRect(grid.aligned(bounds))
      case "r" where allowsFreshSelection:
        if let previous, bounds.contains(previous) {
          fixedPixels = nil
          hover = nil
          adjustRect(grid.aligned(previous))
        }
      default: super.keyDown(with: event)
      }
    }
  }

  private var allowsFreshSelection: Bool {
    marks.isEmpty && !polyline.active && windowCrop == nil && (snappedIndex == nil || !history.hasInkHistory)
  }

  var selectionHint: String {
    if pickingColor { return "点按选区复制色值，Esc 退出取色" }
    if field != nil { return "回车完成，Esc 取消输入" }
    if polyline.active { return AnnotationHints.polyline }
    if choosingWindows {
      let focus = focusDescription.map { "。" + $0 } ?? ""
      let status = "已选 \(chosenWindows.count) 个窗口，可能包含被遮挡内容" + focus
      let mode = dedicated
        ? (windowTargets.isEmpty ? "本屏没有可选窗口" : "点按选择窗口，或用 Tab 和 ⇧Tab 切换后按空格选择")
        : "按住 ⇧ 点按窗口可更改选择"
      let finish = chosenWindows.isEmpty ? "Esc 取消" : "退格撤销，回车确认，Esc 取消"
      return status + "\n" + mode + "。" + finish
    }
    if hoveringEdge && showsResizeHandles { return AnnotationHints.edges }
    if valid {
      if reselecting {
        let edit = rect == bounds ? "拖选新区域或调整边缘" : "拖动调整选区"
        let restore = previous == nil ? "" : "，按 R 恢复原选区"
        return edit + restore + "。回车确认，Esc 返回编辑"
      }
      if action == nil { return "拖动调整选区，回车或双击确认，Esc 取消" }
      let finish = collecting ? "回车收下本张，Esc 取消本张" : "回车复制，Esc 取消"
      if let ink = activeInk {
        let selected = focusedMark != nil || stroke?.moving == true
        let edit = selected ? (ink.isCover ? AnnotationHints.reveal : AnnotationHints.moving) : ink.drawingHint
        return edit + "。" + finish
      }
      if !marks.isEmpty { return "点按标注可修改。" + finish }
      if snappedIndex != nil && !previewingDesktop { return "窗口截图包含被遮挡部分。" + finish }
      if collecting { return "双击或回车收下本张，Esc 取消本张" }
      return "双击编辑，" + finish
    }
    let prompt: String
    if let fixedPixels {
      if let frame = grid.fixed(fixedPixels, at: .zero) { prompt = "点按放置 " + dimensions(of: frame) }
      else { prompt = "指定尺寸超出屏幕" }
    } else {
      prompt = suggestions.isEmpty ? "拖选区域" : "拖选区域或点按窗口"
    }
    let select = prompt + (allowsFreshSelection ? "，按 F 截全屏" : "")
    if reselecting {
      return select + (previous == nil ? "" : "，按 R 恢复原选区") + "。Esc 返回编辑"
    }
    if collecting { return select + "，Esc 取消本张" }
    let windows = allowsWindows && !windowTargets.isEmpty ? "，按住 ⇧ 可多选窗口" : ""
    let picker = windowPicker == nil ? "" : "按空格选窗口，"
    let previousArea = allowsFreshSelection && previous != nil ? "按 R 恢复上次选区，" : ""
    return select + windows + "。" + previousArea + picker + "Esc 取消"
  }

  // A layer-backed capture can move a selection without allocating a full
  // Retina backing store on each drag. Detached drawing keeps AppKit rendering.
  override var wantsUpdateLayer: Bool {
    guard window != nil, frozenOverlay != nil else { return false }
    if choosingWindows { return true }
    guard let opening else { return true }
    guard let display = stillDisplay else { return false }
    return !opening.window && opening.frame(on: display) == bounds
  }

  override func updateLayer() {
    guard let layer, let frozenOverlay else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    if choosingWindows { drawWindows(on: frozenOverlay); return }
    frozenOverlay.update(in: layer, rect: rect, hover: hover,
      handles: !hidingTools && showsResizeHandles, outline: !hidingTools && !valid)
    frozenOverlay.present(opening: opening?.image, still: displayedStill, on: stillDisplay,
                          selection: rect, preview: markPreview, scale: grid.scale)
    if !hidingTools { drawSelectionHints(on: frozenOverlay) }
  }

  override func draw(_ dirtyRect: NSRect) {
    if !wantsUpdateLayer { frozenOverlay?.detach() }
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
      if let still = displayedStill, still.image !== opening?.image, !rect.isEmpty {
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
        let hint = rect.isEmpty ? prompt : (selectingLongCapture ? scrollSizeRestriction : nil) ?? "请扩大截图范围"
        badge(hint + "，Esc 取消", x: bounds.midX, y: bounds.minY + 18, size: 13)
      }
      return
    }
    drawMarks()
    guard !hidingTools else { return }
    if showsResizeHandles {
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
    drawSelectionHints()
  }

  private func drawSelectionHints(on overlay: RegionFrozenOverlay? = nil) {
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
      badge(dimensions(of: frame), x: frame.midX, y: overlaps ? max(6, insideY) : labelY, size: 14, on: overlay)
      let button = bar == nil ? nil : hoveredButton
      let hint: String
      if let scrollNotice { hint = scrollNotice }
      else if let colorFeedback { hint = colorFeedback }
      else if let button { hint = button.hint }
      else { hint = selectionHint }
      let x = button.map { convert($0.bounds, from: $0).midX } ?? bar?.midX ?? frame.midX
      let sizeY = overlaps ? max(6, insideY) : labelY
      let y = captureHintY(selection: frame, toolbar: bar, dimensionsY: sizeY, bounds: bounds)
      lastHintBox = CGRect(x: bounds.minX, y: y - 2, width: bounds.width, height: 36)
      badge(hint, x: x, y: y, size: 13, on: overlay)
    } else {
      badge(selectionHint, x: bounds.midX, y: bounds.minY + 18, size: 13, on: overlay)
    }
  }

  private func drawWindows(on overlay: RegionFrozenOverlay? = nil) {
    let frames = chosenWindows.enumerated().compactMap { index, id -> (Int, CGRect)? in
      guard let surface = windowTargets.first(where: { $0.number == id }) else { return nil }
      let frame = grid.aligned(surface.bounds)
      return frame.isEmpty ? nil : (index + 1, frame)
    }
    let focused = windowTargets.first { $0.number == focusedWindow }.map { grid.aligned($0.bounds) }
    if let overlay, let layer {
      overlay.pickWindows(in: layer, frames: frames.map { $0.1 }, hover: focused ?? hover)
    } else {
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
      if let hover = focused ?? hover, !hover.isEmpty {
        NSColor.white.setStroke()
        let path = NSBezierPath(rect: hover)
        path.setLineDash([5, 4], count: 2, phase: 0)
        path.lineWidth = 1.5
        path.stroke()
      }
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
      func render(_ box: CGRect) {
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
      if let overlay { overlay.badge(box, render: render) } else { render(box) }
    }
    badge(selectionHint, x: bounds.midX, y: bounds.minY + 12, size: bounds.width < 520 ? 12 : 13, on: overlay)
  }

  private func badge(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat,
                     on overlay: RegionFrozenOverlay? = nil) {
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
    func render(_ area: CGRect) {
      NSColor.windowBackgroundColor.setFill()
      NSBezierPath(roundedRect: area, xRadius: 10, yRadius: 10).fill()
      label.draw(in: area.insetBy(dx: 12, dy: 6), withAttributes: attributes)
    }
    if let overlay { overlay.badge(box, render: render) } else { render(box) }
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
