import AppKit
import Testing

@testable import Qiqiao

// All input is delivered to a detached view. No global events, screen reads
// or writes to the general pasteboard are needed for these interactions.
@MainActor private final class AnnotationFixture {
  let frame = CGRect(x: 0, y: 0, width: 1000, height: 700)
  let selection = CGRect(x: 100, y: 100, width: 600, height: 400)
  let view: RegionView
  let display: ShotDisplay
  var actions = [RegionAction]()
  var cancelled = 0
  var windowPicker = 0

  init(scale: CGFloat = 2, collecting: Bool = false) {
    _ = NSApplication.shared
    view = RegionView(frame: frame)
    display = ShotDisplay(id: 8, frame: frame.offsetBy(dx: -1000, dy: 100),
                          quartz: frame.offsetBy(dx: -1000, dy: -100), scale: scale)
    view.collecting = collecting
    view.action = { [weak self] in self?.actions.append($1) }
    view.cancelled = { [weak self] in self?.cancelled += 1 }
    view.configureCapture(on: display, previous: nil, options: ShotOptions(), reselect: false) {
      [weak self] in self?.windowPicker += 1
    }
    view.stillDisplay = display
    view.rect = selection
  }

  var bar: NSStackView? { view.subviews.compactMap { $0 as? NSStackView }.first }

  func key(_ code: UInt16, _ text: String = "", _ flags: NSEvent.ModifierFlags = [],
           type: NSEvent.EventType = .keyDown) throws {
    let event = try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
      timestamp: 0, windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
      isARepeat: false, keyCode: code))
    if type == .keyUp { view.keyUp(with: event) }
    else { view.keyDown(with: event) }
  }

  func pointer(_ type: NSEvent.EventType, _ point: CGPoint, _ flags: NSEvent.ModifierFlags = [],
               count: Int = 1) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0,
      windowNumber: 0, context: nil, eventNumber: 1, clickCount: count, pressure: 1))
  }

  func drag(_ a: CGPoint, _ b: CGPoint, _ flags: NSEvent.ModifierFlags = [], count: Int = 1) throws {
    view.mouseDown(with: try pointer(.leftMouseDown, a, flags, count: count))
    if a != b { view.mouseDragged(with: try pointer(.leftMouseDragged, b, flags, count: count)) }
    view.mouseUp(with: try pointer(.leftMouseUp, b, flags, count: count))
  }

  func click(_ point: CGPoint, _ flags: NSEvent.ModifierFlags = [], count: Int = 1) throws {
    try drag(point, point, flags, count: count)
  }

  func still(window: Bool = false, scale: CGFloat? = nil) throws -> SelectionStill {
    let s = scale ?? display.scale
    let bitmap = try #require(CGContext(data: nil, width: Int(frame.width * s), height: Int(frame.height * s),
      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    bitmap.setFillColor(CGColor(gray: 0.5, alpha: 1))
    bitmap.fill(CGRect(x: 0, y: 0, width: frame.width * s, height: frame.height * s))
    return SelectionStill(image: try #require(bitmap.makeImage()), canvas: display.quartz, scale: s, window: window)
  }
}

@MainActor @Test func regionCropAndUndoKeepOneFrozenFrameAcrossBothDensities() async throws {
  for s: CGFloat in [1, 2] {
    let f = AnnotationFixture(scale: s)
    let view = f.view
    let still = try f.still()
    var reads = 0
    view.freeze = { _ in reads += 1; return still }
    view.freezeOpeningFrame()
    let task = try #require(view.stillTask)
    _ = try await task.value
    try f.key(21, "4")
    try f.drag(CGPoint(x: 160, y: 380), CGPoint(x: 280, y: 240))
    let first = try #require(view.marks.first)
    try f.drag(CGPoint(x: 100, y: 300), CGPoint(x: 400, y: 300))
    #expect(view.rect.minX == 400 && view.marks[0].points[1].x < 0)
    let output = try await still.output(ShotArea(view.rect, on: f.display), marked: true)
    #expect(output.width == Int(300 * s) && output.height == Int(400 * s))
    try f.drag(CGPoint(x: 400, y: 300), CGPoint(x: 100, y: 300))
    let restored = try #require(view.marks.first)
    #expect(abs(restored.points[0].x - first.points[0].x) < 1e-10)
    #expect(restored.strokeReference == first.strokeReference)
    for code: UInt16 in [123, 124, 125, 126] {
      try f.key(code, "", .command)
      let expected = CGRect(x: 100 - (code == 123 ? 1 / s : 0), y: 100 - (code == 125 ? 1 / s : 0),
        width: 600 + (code <= 124 ? 1 / s : 0), height: 400 + (code >= 125 ? 1 / s : 0))
      #expect(view.rect == expected)
      let mark = try #require(view.marks.first?.points.first)
      #expect(abs(view.rect.minX + mark.x * view.rect.width - 160) < 1e-9)
      #expect(abs(view.rect.maxY - mark.y * view.rect.height - 380) < 1e-9)
      try f.key(code, "", [.command, .shift])
      #expect(view.rect == f.selection)
    }
    try f.key(6, "z", .command)
    #expect(view.rect.height == f.selection.height + 1 / s)
    try f.key(6, "z", [.command, .shift])
    #expect(view.rect == f.selection && reads == 1 && view.stillTask == task)
  }
}

@MainActor @Test func regionRetainsSnappedContentAfterDeletingTheLastMark() async throws {
  let f = AnnotationFixture()
  let view = f.view
  view.rect = .zero
  view.suggestions = [f.selection]
  let still = try f.still(window: true)
  view.freeze = { _ in still }
  let point = CGPoint(x: 280, y: 300)
  try f.click(point)
  let task = try #require(view.stillTask)
  _ = try await task.value
  try f.key(29, "0")
  try f.click(point)
  try f.key(123, "", [.command, .shift])
  #expect(view.rect.minX == 100.5 && view.requiresCrop)
  try f.click(point)
  try f.key(51)
  #expect(view.requiresCrop && view.marks.isEmpty)
  let output = try await still.output(ShotArea(view.rect, on: f.display), marked: view.requiresCrop)
  #expect(output.width == 1199 && output.height == 800)
  try f.drag(CGPoint(x: 100.5, y: 300), CGPoint(x: 12, y: 300))
  #expect(view.rect == f.selection && view.snappedIndex == 0 && view.stillTask == task)
  #expect(!view.requiresCrop)
}

@MainActor @Test func regionRedoMaskAfterOpeningEditorUsesTheActualWindowPixels() async throws {
  for scale: CGFloat in [1, 2] {
    let f = AnnotationFixture(scale: scale)
    let view = f.view
    view.rect = .zero
    view.suggestions = [f.selection]
    let snapped = try f.still(window: true)
    view.freeze = { _ in snapped }
    try f.click(.init(x: 300, y: 300))
    let still = try #require(view.stillTask)
    _ = try await still.value
    try f.key(26, "7")
    try f.drag(.init(x: 120, y: 385), .init(x: 156, y: 325))
    try f.key(6, "z", .command)
    let history = view.selectionHistory
    guard history.marks.isEmpty, history.canRedo else { Issue.record("遮挡未进入重做栈"); return }
    let area = try ShotArea(view.rect, on: f.display)
    let output = try await snapped.output(area, history: history, adjusted: view.requiresCrop)
    let size = CGSize(width: output.width, height: output.height)
    #expect(size == CGSize(width: 600 * scale, height: 400 * scale))
    var editor = history.forEditor(content: size, padding: 0)
    editor.redo()
    let mark = try #require(editor.marks.first)
    #expect(mark.coverage(in: size).minX == 20 * scale - 1)
    #expect(mark.coverage(in: size).minY == 115 * scale - 1)
    let result = try #require(Flatten.image(output, marks: editor.marks))
    let rgba = try #require(result.dataProvider?.data) as Data
    let pixel = Int(140 * scale) * result.bytesPerRow + Int(35 * scale) * 4
    // The overlay uses the selected cover pigment (white by default).
    // Compare against fixed image coordinates, independent of that setting.
    let expected = Mark(ink: .redact, points: [.init(x: 20.0 / 600, y: 115.0 / 400),
      .init(x: 56.0 / 600, y: 175.0 / 400)], pigment: mark.pigment)
    let reference = try #require(Flatten.image(output, marks: [expected]))
    let bytes = try #require(reference.dataProvider?.data) as Data
    #expect(bytes == rgba)
    #expect(rgba[pixel + 3] == 255)
    #expect(rgba[pixel..<(pixel + 3)] != rgba[0..<3])
    let unedited = try await snapped.output(area, history: MarkHistory(), adjusted: false)
    #expect(unedited === snapped.image)
  }
}

@MainActor @Test func regionFullDisplayNeverReplaysWindowCropOnDesktopPixels() async throws {
  let f = AnnotationFixture()
  let view = f.view
  view.rect = .zero
  view.suggestions = [f.selection]
  let snapped = try f.still(window: true)
  let desktop = try f.still()
  view.freeze = { index in index == nil ? desktop : snapped }
  try f.click(.init(x: 300, y: 300))
  let first = try #require(view.stillTask)
  _ = try await first.value
  try f.key(3, "f")
  #expect(view.rect == f.frame && view.snappedIndex == nil)
  try f.key(6, "z", .command)
  let current = try #require(view.stillTask)
  let result = try await current.value
  #expect(view.rect == f.frame && !result.window || view.rect == f.selection && result.window && view.snappedIndex == 0)
}

@MainActor @Test func regionSpanningWindowUsesTheCompositedFrameDensityForEachEdge() async throws {
  let f = AnnotationFixture(scale: 1)
  let view = f.view
  view.rect = .zero
  view.suggestions = [f.selection]
  let still = try f.still(window: true, scale: 2)
  view.plannedWindowScale = { index in index == 0 ? 2 : nil }
  view.freeze = { _ in still }
  try f.click(CGPoint(x: 250, y: 270))
  #expect(view.outputScale == 2)
  _ = try await view.stillTask?.value
  try f.key(22, "6")
  try f.drag(CGPoint(x: 150, y: 410), CGPoint(x: 210, y: 300))
  let initial = try #require(view.marks.first)
  #expect(initial.strokeReference == 6)
  for edge: UInt16 in [123, 124, 125, 126] { try f.key(edge, "", [.command, .shift]) }
  _ = try await view.stillTask?.value
  try f.key(6, "z", .command)
  #expect(view.rect.maxY == f.selection.maxY && view.rect.width == f.selection.width - 1)
  try f.key(6, "z", [.command, .shift])
  #expect(view.rect == f.selection.insetBy(dx: 0.5, dy: 0.5))
  let area = try ShotArea(view.rect, on: f.display, pixelScale: view.outputScale)
  let image = try await still.output(area, marked: true)
  #expect(image.width == 1198 && image.height == 798)
  let before = initial.coverage(in: CGSize(width: 1200, height: 800))
  let after = view.marks[0].coverage(in: CGSize(width: image.width, height: image.height))
  #expect(after == before.offsetBy(dx: -1, dy: -1))
}

@MainActor @Test func regionInPlaceCopyAfterUndoNeverIncludesTheOtherScreen() async throws {
  let f = AnnotationFixture(scale: 1)
  let view = f.view
  let display = f.display
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  view.rect = .zero
  view.suggestions = [f.selection]
  let still = try f.still(window: true, scale: 2)
  view.plannedWindowScale = { _ in 2 }
  view.freeze = { _ in still }
  view.colorBoard = { board }
  view.copyInPlace = { request in
    let frame = try #require(request.frozen)
    return try await request.png(from: frame.value, on: display, shadow: true)
  }
  try f.click(CGPoint(x: 250, y: 270))
  _ = try await view.stillTask?.value
  try f.key(123, "", [.command, .shift])
  try f.key(6, "z", .command)
  try #require(view.rect == f.selection && view.selectionHistory.hasCropHistory && !view.requiresCrop)
  try f.key(36, "\r", .option)
  await view.copyTask?.value
  let area = try ShotArea(view.rect, on: display, pixelScale: view.outputScale)
  let expected = try await still.output(area, history: view.selectionHistory, adjusted: false)
  let png = try #require(board.data(forType: .png))
  let bitmap = try #require(NSBitmapImageRep(data: png))
  #expect(bitmap.pixelsWide == 1200 && bitmap.pixelsHigh == 800)
  let expectedBytes = try await Flatten.png(expected, marks: [])
  #expect(png == expectedBytes && f.actions.isEmpty && view.selectionHistory.canRedo)
}

@MainActor @Test func regionDelayedWindowKeepsItsSourceAndClampsAnExplicitCrop() throws {
  let f = AnnotationFixture(scale: 1)
  let view = f.view
  view.rect = .zero
  view.suggestions = [f.selection]
  view.plannedWindowScale = { _ in 2 }
  try f.click(CGPoint(x: 230, y: 300))
  #expect(view.stillTask == nil && view.snappedIndex == 0)
  try f.key(124, "", [.command, .shift])
  #expect(view.requiresCrop && view.snappedIndex == 0)
  #expect(view.rect.maxX == 699.5)
  try f.drag(CGPoint(x: 699.5, y: 300), CGPoint(x: 860, y: 300))
  #expect(view.rect == f.selection && view.snappedIndex == 0 && !view.requiresCrop)
}

@MainActor @Test func regionDelayedAnnotationsWaitForTheSameFinalFrame() async throws {
  for collecting in [false, true] {
    let f = AnnotationFixture(collecting: collecting)
    let still = try f.still()
    var reads = 0
    f.view.delayedFrame = { _ in
      reads += 1
      return still
    }
    try f.key(22, "6")
    let frozen = try #require(f.view.stillTask)
    try f.drag(CGPoint(x: 180, y: 220), CGPoint(x: 265, y: 360))
    #expect(f.view.marks.isEmpty)
    _ = try await frozen.value
    try f.drag(CGPoint(x: 180, y: 220), CGPoint(x: 265, y: 360))
    #expect(f.view.marks.first?.ink.isCover == true)
    try f.key(124, "", [.shift, .command])
    try f.key(21, "4")
    #expect(f.view.takeStillTask() == frozen && reads == 1)
  }
}

@MainActor @Test func regionFixedSizePlacementCommitsHistoryBeforeTheNextStroke() throws {
  let f = AnnotationFixture(scale: 1)
  f.view.fixedPixels = CGSize(width: 200, height: 160)
  f.view.rect = CGRect(x: 10, y: 30, width: 200, height: 160)
  try f.key(124)
  let first = f.view.rect
  try f.click(CGPoint(x: 600, y: 360))
  let next = f.view.rect
  #expect(next != first)
  try f.key(21, "4")
  try f.drag(CGPoint(x: next.midX - 20, y: next.midY), CGPoint(x: next.midX + 20, y: next.midY))
  #expect(f.view.marks.count == 1)
  try f.key(6, "z", .command)
  #expect(f.view.rect == next && f.view.marks.isEmpty)
  try f.key(6, "z", .command)
  #expect(f.view.rect == first)
}

@MainActor @Test func regionOptionDragCopiesAndShiftLocksWithoutChangingTheSource() throws {
  let f = AnnotationFixture()
  try f.key(18, "1")
  let point = CGPoint(x: 160, y: 380)
  try f.drag(point, CGPoint(x: 300, y: 340), .shift)
  let original = try #require(f.view.marks.first)
  let size = CGSize(width: 1200, height: 800)
  #expect(original.bounds(size).size == CGSize(width: 280, height: 280))
  try f.drag(point, CGPoint(x: 360, y: 340), [.option, .shift])
  let duplicate = try #require(f.view.marks.last)
  #expect(f.view.marks == [original, duplicate] && duplicate.style == original.style)
  #expect(duplicate.bounds(size) == original.bounds(size).offsetBy(dx: 400, dy: 0))
  try f.key(6, "z", .command)
  #expect(f.view.marks == [original])
  try f.click(point, .option)
  #expect(f.view.marks == [original])
  let from = CGPoint(x: 250, y: 380)
  let to = CGPoint(x: 290, y: 295)
  f.view.mouseDown(with: try f.pointer(.leftMouseDown, from))
  f.view.mouseDragged(with: try f.pointer(.leftMouseDragged, to))
  f.view.mouseUp(with: try f.pointer(.leftMouseUp, to, .shift))
  let moved = f.view.marks[0].bounds(size)
  let expected = original.bounds(size).offsetBy(dx: 0, dy: 170)
  #expect(moved.minX == expected.minX && moved.maxX == expected.maxX)
  #expect(abs(moved.minY - expected.minY) < 1e-9 && abs(moved.maxY - expected.maxY) < 1e-9)
  try f.key(6, "z", .command)
  #expect(f.view.marks == [original])
}

@MainActor @Test func annotationHintsTrackAvailableCommandsWithoutChangingShortcutMeaning() throws {
  for collecting in [false, true] {
    let f = AnnotationFixture(collecting: collecting)
    let bar = try #require(f.bar)
    let controls = bar.arrangedSubviews.compactMap { $0 as? NSButton }
    let palette = try #require(f.view.subviews.compactMap { $0 as? NSStackView }.first { $0 !== bar })
    let widths = try #require(palette.arrangedSubviews.compactMap { $0 as? NSSegmentedControl }.first)
    for item in EditorCommands.tools {
      guard let ink = item.ink else { continue }
      let key = String(item.id)
      let action = try #require(RegionAction.drawingKeys[key])
      let button = try #require(controls.first { $0.tag == action.rawValue })
      #expect(button.accessibilityLabel() == item.title)
      #expect(button.accessibilityHelp() == item.help)
      #expect(item.help.contains(key) && item.help.contains("空格"))
      try f.key(18, key)
      let hint = f.view.selectionHint
      #expect(hint.contains(collecting ? "回车收下本张" : "回车复制"))
      #expect(hint.contains(collecting ? "Esc 取消本张" : "Esc 取消"))
      #expect(!hint.contains("·") && !hint.contains("空格"))
      if ink.isCover { #expect(hint.contains("无法还原")) }
      if ink == .line { #expect(hint.contains("折线")) }
      if ink == .highlight { #expect(hint.contains("实色遮挡")) }
      switch ink {
      case .label, .number:
        #expect(widths.accessibilityLabel() == "字号" && widths.label(forSegment: 2) == "大")
      case .redact, .highlight, .mosaic:
        #expect(palette.isHidden || widths.isHidden)
      default:
        #expect(widths.accessibilityLabel() == "粗细" && widths.label(forSegment: 2) == "粗")
      }
    }
    let copy = try #require(controls.first { $0.tag == RegionAction.copy.rawValue })
    let help = try #require(copy.accessibilityHelp())
    #expect(help.contains("⌥") == !collecting)
    #expect(help.contains("不更改剪贴板") == collecting)
    #expect(f.actions.isEmpty && f.cancelled == 0)
  }
}

@MainActor @Test func regionPolylineHasLocalUndoEscapeAndSingleHistoryEntry() throws {
  let f = AnnotationFixture()
  try f.key(20, "3")
  let a = CGPoint(x: 160, y: 460), b = CGPoint(x: 400, y: 455), c = CGPoint(x: 410, y: 300)
  try f.click(a)
  f.view.mouseMoved(with: try f.pointer(.mouseMoved, b))
  #expect(f.view.selectionHint.contains("节点") && f.view.marks.isEmpty)
  #expect(f.view.selectionHint.contains("Esc 取消折线") && !f.view.selectionHint.contains("回车复制"))
  try f.click(b, .shift)
  try f.click(c)
  try f.key(51)
  try f.click(c, .shift)
  try f.key(36)
  let line = try #require(f.view.marks.first)
  #expect(line.points == [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.5, y: 0.1), CGPoint(x: 0.5, y: 0.5)])
  #expect(f.actions.isEmpty)
  try f.key(6, "z", .command)
  #expect(f.view.marks.isEmpty)
  try f.click(a)
  try f.click(b)
  try f.key(53)
  #expect(f.view.marks.isEmpty && f.cancelled == 0)
  try f.click(a)
  try f.click(b)
  try f.click(b, count: 2)
  #expect(f.view.marks.count == 1 && f.view.marks[0].points.count == 2)
  try f.drag(CGPoint(x: 150, y: 200), CGPoint(x: 490, y: 260))
  #expect(f.view.marks.count == 2 && f.view.marks[1].points.count == 2)
}

@MainActor @Test func regionSpaceIsTemporaryAndNeverOverridesTextOrWindowSelection() throws {
  let f = AnnotationFixture()
  let bar = try #require(f.bar)
  try f.key(49, " ")
  #expect(f.windowPicker == 1 && !bar.isHidden)
  try f.key(21, "4")
  try f.key(49, " ")
  #expect(bar.isHidden && f.windowPicker == 1)
  try f.key(49, " ", .shift, type: .keyUp)
  #expect(!bar.isHidden && f.view.tool == .arrow)
  let panel = NSPanel(contentRect: f.frame, styleMask: [.borderless, .nonactivatingPanel],
                      backing: .buffered, defer: false)
  panel.contentView = f.view
  try f.key(49, " ")
  #expect(bar.isHidden)
  NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
  #expect(!bar.isHidden && f.view.tool == .arrow)
  panel.contentView = nil
  try f.key(25, "9")
  try f.click(CGPoint(x: 200, y: 300))
  let field = try #require(f.view.subviews.compactMap { $0 as? NSTextField }.first)
  #expect(f.view.selectionHint.contains("Esc 取消输入") && !f.view.selectionHint.contains("回车复制"))
  field.stringValue = "测试 输入"
  try f.key(49, " ")
  try f.key(123, "", .command)
  try f.key(18, "1")
  #expect(!bar.isHidden && f.view.rect == f.selection && f.view.tool == .label)
  #expect(f.actions.isEmpty && f.windowPicker == 1)
  try f.key(53)
  #expect(f.cancelled == 0 && f.view.marks.isEmpty && field.superview == nil)
  try f.key(53)
  #expect(f.cancelled == 1)
}

// Exercise both sides of the key-window transition without activating the
// test runner, claiming system focus or ordering a panel on a real desktop.
@MainActor private final class InputHost: NSPanel {
  override var canBecomeKey: Bool { true }
  override func makeKey() { if !isKeyWindow { becomeKey() } }
}

private final class WidthScrollEvent: NSEvent, @unchecked Sendable {
  weak var host: NSWindow?
  override var window: NSWindow? { host }
  var point = NSPoint.zero
  var delta: CGFloat = 1
  var precise = false
  override var locationInWindow: NSPoint { point }
  override var type: NSEvent.EventType { .scrollWheel }
  override var modifierFlags: NSEvent.ModifierFlags { [] }
  override var scrollingDeltaX: CGFloat { 0 }
  override var scrollingDeltaY: CGFloat { delta }
  override var deltaX: CGFloat { 0 }
  override var deltaY: CGFloat { delta }
  override var hasPreciseScrollingDeltas: Bool { precise }
  override var phase: NSEvent.Phase { [] }
  override var momentumPhase: NSEvent.Phase { [] }
}

@MainActor @Test func regionOnlyAdjustsTheHoveredVisibleWidthControl() throws {
  let f = AnnotationFixture()
  try f.key(21, "4")
  try f.drag(CGPoint(x: 200, y: 340), CGPoint(x: 360, y: 260))
  let first = try #require(f.view.marks.first)
  let widths = try #require(f.view.subviews.compactMap { $0 as? NSStackView }
    .flatMap(\.arrangedSubviews).compactMap { $0 as? NSSegmentedControl }.first)
  let host = InputHost(contentRect: f.frame, styleMask: [.borderless, .nonactivatingPanel],
                       backing: .buffered, defer: false)
  host.contentView = f.view
  defer { host.contentView = nil }
  host.makeKey()
  try #require(host.isKeyWindow && !host.isVisible)
  let wheel = WidthScrollEvent()
  wheel.host = host
  wheel.delta = first.weight == 1.7 ? -1 : 1
  wheel.point = widths.convert(CGPoint(x: -8, y: -12), to: nil)
  widths.scrollWheel(with: wheel)
  #expect(f.view.marks == [first])
  wheel.point = widths.convert(CGPoint(x: widths.bounds.midX, y: widths.bounds.midY), to: nil)
  wheel.precise = true
  let step = wheel.delta
  wheel.delta = 8 * step
  widths.scrollWheel(with: wheel)
  host.resignKey()
  try #require(!host.isKeyWindow)
  wheel.delta = 12 * step
  widths.scrollWheel(with: wheel)
  #expect(f.view.marks == [first])
  host.makeKey()
  wheel.delta = 4 * step
  widths.scrollWheel(with: wheel)
  #expect(f.view.marks == [first])
  wheel.delta = 8 * step
  widths.scrollWheel(with: wheel)
  let changed = try #require(f.view.marks.first)
  #expect(changed.weight != first.weight && first.points == changed.points)
  try f.key(49, " ")
  wheel.precise = false
  wheel.delta = -step
  widths.scrollWheel(with: wheel)
  #expect(f.view.marks == [changed])
  try f.key(49, " ", type: .keyUp)
  try f.key(6, "z", .command)
  #expect(f.view.marks == [first])
}

@MainActor @Test func regionTransfersAnInFlightOpeningFrameWithoutASecondCapture() async throws {
  let f = AnnotationFixture()
  let image = try f.still()
  let view = f.view
  var reads = 0
  view.freeze = { _ in
    reads += 1
    await Task.yield()
    return image
  }
  view.freezeOpeningFrame()
  view.openingFrameTimedOut()
  view.rect = .zero
  view.rect = f.selection
  let transferred = try #require(view.takeStillTask())
  view.discardStill(keepOpening: false)
  let frame = try await transferred.value
  #expect(frame.image === image.image && reads == 1 && !transferred.isCancelled)
}

@MainActor @Test func regionCopyKeepsHistoryAndRefusesInterveningClipboardWrites() async throws {
  let f = AnnotationFixture()
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let still = try f.still()
  let display = f.display
  var writes = [Int]()
  var interfere = false
  f.view.colorBoard = { board }
  f.view.didCopyInPlace = { writes.append($0) }
  f.view.copyInPlace = { request in
    let png = try await request.png(from: still, on: display, shadow: false)
    if interfere {
      board.clearContents()
      board.setString("newer", forType: .string)
    }
    return png
  }
  try f.key(22, "6")
  try f.drag(CGPoint(x: 200, y: 230), CGPoint(x: 460, y: 410))
  let masks = f.view.marks
  try f.key(36, "\r", .option)
  await f.view.copyTask?.value
  #expect(writes == [board.changeCount] && f.actions.isEmpty)
  let png = try #require(board.data(forType: .png))
  let bitmap = try #require(NSBitmapImageRep(data: png))
  #expect(bitmap.pixelsWide == 1200 && bitmap.pixelsHigh == 800)
  #expect(f.view.rect == f.selection && f.view.marks == masks && f.view.tool == .mosaic)
  try f.key(6, "z", .command)
  #expect(f.view.marks.isEmpty)
  try f.key(6, "z", [.command, .shift])
  interfere = true
  try f.key(36, "\r", .option)
  await f.view.copyTask?.value
  #expect(writes.count == 1 && board.string(forType: .string) == "newer")
  #expect(f.view.marks == masks && f.actions.isEmpty)
  try f.key(36, "\r", .command)
  try f.key(36, "\r")
  #expect(f.actions == [.copyAndSave, .copy])
}

@MainActor @Test func regionCollectionLimitsCommandsAndDoesNotWriteToClipboard() throws {
  let f = AnnotationFixture(collecting: true)
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()
  board.setString("unchanged", forType: .string)
  let version = board.changeCount
  f.view.colorBoard = { board }
  let bar = try #require(f.bar)
  let buttons = bar.arrangedSubviews.compactMap { $0 as? NSButton }
  #expect(buttons.count == RegionAction.allCases.filter(\.availableWhileCollecting).count)
  #expect(buttons.allSatisfy { RegionAction(rawValue: $0.tag)?.availableWhileCollecting == true })
  #expect(f.view.selectionHint.contains("收下本张") && !f.view.selectionHint.contains("取色"))
  for key in ["o", "i", "q", "t", "s"] { try f.key(1, key) }
  try f.key(49, " ")
  #expect(f.actions.isEmpty && f.windowPicker == 0)
  try f.key(36, "\r")
  try f.click(CGPoint(x: 200, y: 300), count: 2)
  try f.key(14, "e", .command)
  #expect(f.actions == [.copy, .copy, .annotate])
  #expect(board.changeCount == version && board.string(forType: .string) == "unchanged")
  try f.key(53)
  #expect(f.cancelled == 1)
}

@MainActor @Test func regionCancelledReselectionKeepsTheWindowFrameAndRedo() async throws {
  let f = AnnotationFixture(scale: 1)
  let view = f.view
  let host = InputHost(contentRect: f.frame, styleMask: [.borderless, .nonactivatingPanel],
                       backing: .buffered, defer: false)
  host.contentView = view
  defer { host.contentView = nil }
  view.rect = .zero
  view.suggestions = [f.selection]
  view.plannedWindowScale = { _ in 2 }
  let desktop = try f.still()
  let snapped = try f.still(window: true, scale: 2)
  var reads = [Int?]()
  view.freeze = { index in
    reads.append(index)
    return index == nil ? desktop : snapped
  }
  view.freezeOpeningFrame()
  _ = try await view.stillTask?.value
  try f.click(.init(x: 200, y: 250))
  let frozen = try #require(view.stillTask)
  _ = try await frozen.value
  try f.key(21, "4")
  try f.drag(.init(x: 210, y: 330), .init(x: 400, y: 210))
  let original = try #require(view.marks.first)
  try f.key(6, "z", .command)
  let history = view.selectionHistory
  try #require(history.canRedo && view.marks.isEmpty)
  let outside = CGPoint(x: 810, y: 540), end = CGPoint(x: 510, y: 440)
  for path in ["resign", "escape", "empty"] {
    view.mouseDown(with: try f.pointer(.leftMouseDown, outside))
    view.mouseDragged(with: try f.pointer(.leftMouseDragged, end))
    #expect(view.rect != f.selection && view.outputScale == nil)
    if path == "resign" { host.resignKey() }
    if path == "escape" { try f.key(53) }
    view.mouseUp(with: try f.pointer(.leftMouseUp, path == "empty" ? outside : end))
    #expect(view.rect == f.selection && view.snappedIndex == 0 && view.outputScale == 2)
    #expect(view.stillTask == frozen && !frozen.isCancelled && !view.requiresCrop)
    #expect(view.selectionHistory == history && reads == [nil, 0] && f.cancelled == 0)
  }
  let restored = try #require(view.stillTask)
  let frame = try await restored.value
  #expect(frame.window && frame.image === snapped.image)
  let area = try ShotArea(view.rect, on: f.display, pixelScale: view.outputScale)
  let output = try await frame.output(area, history: view.selectionHistory, adjusted: view.requiresCrop)
  #expect(output.width == 1200 && output.height == 800)
  try f.key(6, "z", [.shift, .command])
  #expect(view.marks == [original])
  try f.key(6, "z", .command)
  try f.drag(outside, end)
  let replaced = try #require(view.stillTask)
  let region = try await replaced.value
  #expect(view.snappedIndex == nil && region.image === desktop.image && view.outputScale == nil)
  #expect(!view.selectionHistory.canRedo && reads == [nil, 0])
}

@MainActor @Test func regionMouseAndKeyboardKeepTheSnappedWindowWhenAMaskCanBeRedone() async throws {
  for fullScreen in [false, true] {
    let f = AnnotationFixture(scale: 1)
    let view = f.view
    let window = fullScreen ? f.frame : CGRect(x: 100, y: 120, width: 360, height: 180)
    let middle = CGPoint(x: window.midX, y: window.midY)
    let right = CGPoint(x: middle.x + 1, y: middle.y)
    view.rect = .zero
    view.suggestions = [window]
    view.plannedWindowScale = { _ in 2 }
    let desktop = try f.still(), snapped = try f.still(window: true, scale: 2)
    view.freeze = { index in index == nil ? desktop : snapped }
    view.freezeOpeningFrame()
    _ = try await view.stillTask?.value
    try f.click(middle)
    let task = try #require(view.stillTask)
    _ = try await task.value
    try f.key(26, "7")
    try f.drag(middle, .init(x: middle.x + 52, y: middle.y + 24))
    let mask = try #require(view.marks.first)
    try f.key(6, "z", .command)
    try f.key(26, "7")
    let undone = view.selectionHistory
    try #require(view.tool == nil && view.marks.isEmpty && undone.canRedo)

    view.mouseDown(with: try f.pointer(.leftMouseDown, middle))
    view.mouseDragged(with: try f.pointer(.leftMouseDragged, right))
    #expect(view.rect == window && view.outputScale == 2)
    view.mouseUp(with: try f.pointer(.leftMouseUp, right))
    #expect(view.rect == window && view.snappedIndex == 0 && view.stillTask == task)
    #expect(view.selectionHistory == undone && view.outputScale == 2 && !view.requiresCrop)
    try f.key(124)
    #expect(view.rect == window && view.selectionHistory == undone && view.stillTask == task)
    try f.key(6, "z", [.command, .shift])
    #expect(view.marks == [mask] && mask.ink == .redact)
    let restored = try #require(view.stillTask)
    let frame = try await restored.value
    let area = try ShotArea(view.rect, on: f.display, pixelScale: view.outputScale)
    let image = try await frame.output(area, history: view.selectionHistory, adjusted: view.requiresCrop)
    #expect(frame.image === snapped.image)
    #expect(image.width == Int(window.width * 2) && image.height == Int(window.height * 2))
  }
}

@MainActor @Test func regionMovingAnUneditedWindowStillSwitchesToTheOpeningDesktop() async throws {
  let f = AnnotationFixture(scale: 1)
  let view = f.view
  view.rect = .zero
  view.suggestions = [f.selection]
  view.plannedWindowScale = { _ in 2 }
  let desktop = try f.still(), window = try f.still(window: true, scale: 2)
  view.freeze = { index in index == nil ? desktop : window }
  view.freezeOpeningFrame()
  let opening = try #require(view.stillTask)
  _ = try await opening.value
  let point = CGPoint(x: 230, y: 200)
  try f.click(point)
  _ = try await view.stillTask?.value
  try #require(view.snappedIndex == 0 && view.outputScale == 2)
  try f.drag(point, .init(x: point.x + 1, y: point.y))
  #expect(view.rect == f.selection.offsetBy(dx: 1, dy: 0))
  #expect(view.snappedIndex == nil && view.outputScale == nil && view.stillTask == opening)
  #expect(!view.selectionHistory.canUndo && !view.selectionHistory.canRedo)
}

@MainActor @Test func regionPendingWindowAndCroppedSelectionSurviveFocusLoss() async throws {
  let f = AnnotationFixture(scale: 1)
  let view = f.view
  let host = InputHost(contentRect: f.frame, styleMask: [.borderless, .nonactivatingPanel],
                       backing: .buffered, defer: false)
  host.contentView = view
  defer { host.contentView = nil }
  view.rect = .zero
  view.suggestions = [f.selection]
  view.plannedWindowScale = { _ in 2 }
  let desktop = try f.still(), window = try f.still(window: true, scale: 2)
  var reads = [Int?]()
  view.freeze = { index in
    reads.append(index)
    await Task.yield()
    return index == nil ? desktop : window
  }
  view.freezeOpeningFrame()
  _ = try await view.stillTask?.value
  try f.click(.init(x: 220, y: 230))
  let pending = try #require(view.stillTask)
  let outside = CGPoint(x: 840, y: 580), end = CGPoint(x: 940, y: 650)
  // No suspension before the drag. The window frame arrives during its preview.
  view.mouseDown(with: try f.pointer(.leftMouseDown, outside))
  view.mouseDragged(with: try f.pointer(.leftMouseDragged, end))
  let result = try await pending.value
  #expect(result.image === window.image && view.outputScale == nil)
  host.resignKey()
  view.mouseUp(with: try f.pointer(.leftMouseUp, end))
  #expect(view.rect == f.selection && view.stillTask == pending && view.outputScale == 2)
  #expect(view.snappedIndex == 0 && !view.requiresCrop && !pending.isCancelled)

  try f.key(123, "", [.command, .shift])
  let cropped = view.rect, history = view.selectionHistory
  try #require(view.requiresCrop && cropped.minX == f.selection.minX + 0.5)
  view.mouseDown(with: try f.pointer(.leftMouseDown, outside))
  view.mouseDragged(with: try f.pointer(.leftMouseDragged, end))
  #expect(view.rect.minX == outside.x && view.rect.maxY == end.y)
  host.resignKey()
  #expect(view.rect == cropped && view.requiresCrop && view.selectionHistory == history)
  #expect(view.snappedIndex == 0 && view.outputScale == 2 && view.stillTask == pending)
  try f.key(6, "z", .command)
  #expect(view.rect == f.selection && !view.requiresCrop && reads == [nil, 0])
}

@MainActor @Test func regionScrollChecksTheActualStreamBeforeOfferingToRemoveRedaction() async throws {
  let cases: [(screen: CGFloat, window: CGFloat, width: CGFloat, allowed: Bool)] = [
    (1, 2, 48, false), (1, 2, 60, false), (1, 2, 95, false), (1, 2, 95.5, false),
    (1, 2, 96, true), (1, 1, 95, false), (2, 2, 47.5, false), (2, 2, 48, true)
  ]
  for sample in cases {
    let f = AnnotationFixture(scale: sample.screen)
    let view = f.view
    view.rect = .zero
    view.suggestions = [CGRect(x: 100, y: 120, width: ceil(sample.width), height: 315)]
    view.plannedWindowScale = { _ in sample.window }
    let snapped = try f.still(window: true, scale: sample.window)
    view.freeze = { _ in snapped }
    try f.click(.init(x: 120, y: 220))
    let task = try #require(view.stillTask)
    _ = try await task.value
    if sample.width != ceil(sample.width) { try f.key(123, "", [.command, .shift]) }
    try #require(view.rect.width == sample.width && view.outputScale == sample.window)
    if !sample.allowed {
      try f.key(1, "s")
      #expect(view.scrollNotice == "请扩大截图范围" && f.actions.isEmpty)
    }
    try f.key(26, "7")
    try f.drag(.init(x: 110, y: 200), .init(x: 132, y: 300))
    let history = view.selectionHistory
    try #require(history.marks.first?.ink == .redact)
    try f.key(1, "s")
    let clear = view.subviews.compactMap { $0 as? NSButton }.first { $0.title.contains("开始长截图") }
    #expect((clear != nil) == sample.allowed)
    #expect(view.selectionHistory == history && f.actions.isEmpty)
    if sample.allowed {
      if sample.screen == 2 {
        // The target screen's scale changed after the prompt was presented.
        view.pixelScale = 1
        clear?.performClick(nil)
        #expect(view.selectionHistory == history && f.actions.isEmpty && clear?.superview == nil)
        view.pixelScale = sample.screen
        try f.key(1, "s")
      }
      clear?.performClick(nil)
      #expect(f.actions == [.scroll] && view.marks.isEmpty)
    } else {
      #expect(view.scrollNotice == "请扩大截图范围" && view.stillTask == task)
    }
  }
}

@MainActor @Test func regionScrollRejectsOnlyHeightsAboveTheScanLimit() throws {
  _ = NSApplication.shared
  let view = RegionView(frame: CGRect(x: 0, y: 0, width: 400, height: 4300))
  view.configureLongCapture(scale: 2)
  let limit: CGFloat = 8192 / 2
  var heights = [CGFloat]()
  view.selected = { heights.append($0.height) }
  for height in [limit + 0.5, limit] {
    let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
      timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    let up = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: .init(x: 150, y: height),
      modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    view.mouseDown(with: down)
    view.mouseUp(with: up)
  }
  #expect(heights == [limit])
}

@MainActor @Test func regionLongCaptureIgnoresLateMouseUpUntilANewDrag() throws {
  _ = NSApplication.shared
  for regainKey in [false, true] {
    let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
    let view = RegionView(frame: bounds)
    view.configureLongCapture(scale: 1)
    let host = InputHost(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
    host.contentView = view
    defer { host.contentView = nil }
    func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
      try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
        windowNumber: host.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    var selections = [CGRect]()
    view.selected = { selections.append($0) }
    let start = CGPoint(x: 100, y: 200), end = CGPoint(x: 380, y: 490)
    host.makeKey()
    view.mouseDown(with: try event(.leftMouseDown, start))
    view.mouseDragged(with: try event(.leftMouseDragged, end))
    try #require(view.rect == CGRect(x: 100, y: 200, width: 280, height: 290))
    host.resignKey()
    if regainKey { host.makeKey() }
    view.mouseUp(with: try event(.leftMouseUp, end))
    #expect(view.rect.isEmpty && selections.isEmpty)
    host.makeKey()
    view.mouseDown(with: try event(.leftMouseDown, .init(x: 120, y: 160)))
    view.mouseDragged(with: try event(.leftMouseDragged, end))
    view.mouseUp(with: try event(.leftMouseUp, end))
    #expect(selections == [CGRect(x: 120, y: 160, width: 260, height: 330)])
  }
}

@MainActor @Test func regionFocusLossDropsPendingStrokeAndRestoresResizePreview() throws {
  let f = AnnotationFixture()
  let panel = NSPanel(contentRect: f.frame, styleMask: [.borderless, .nonactivatingPanel],
                      backing: .buffered, defer: false)
  panel.contentView = f.view
  defer { panel.contentView = nil }
  try f.key(23, "5")
  try f.drag(CGPoint(x: 145, y: 190), CGPoint(x: 425, y: 190))
  let history = f.view.selectionHistory
  try #require(history.marks.count == 1)
  let edge = CGPoint(x: f.selection.minX + 0.5, y: f.selection.midY)
  for start in [CGPoint(x: 145, y: 330), edge] {
    let end = CGPoint(x: 170, y: 338)
    f.view.mouseDown(with: try f.pointer(.leftMouseDown, start))
    f.view.mouseDragged(with: try f.pointer(.leftMouseDragged, end))
    if start == edge { #expect(f.view.rect != f.selection) }
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
    #expect(f.view.rect == f.selection && f.view.selectionHistory == history)
    f.view.mouseUp(with: try f.pointer(.leftMouseUp, end))
    #expect(f.view.rect == f.selection && f.view.selectionHistory == history)
  }
  try f.key(6, "z", .command)
  #expect(f.view.marks.isEmpty && f.view.tool == .pen)
}
