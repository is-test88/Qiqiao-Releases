import AppKit
import Testing
@testable import Qiqiao

@MainActor private func toolKey(_ code: UInt16, _ text: String = "", flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
  try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
    windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
    isARepeat: false, keyCode: code))
}

@MainActor @Test func directToolPickerKeepsWorkspaceAndRejectsStaleRows() async throws {
  _ = NSApplication.shared
  let model = Model()
  model.settings = true
  model.query = "配置"
  let clips = ["alpha", "beta"].map {
    Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data($0.utf8)]],
      title: $0, source: "unit", size: $0.utf8.count)
  }
  model.history.entries = clips
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  var closed = 0
  let session = PickerSession(model: model, target: nil, copy: {
    $1.write($0, to: board, alwaysPlain: false)?.version
  }) { closed += 1 }
  await session.refresh(session.request)
  #expect(session.rows.count == 2)
  let down = try toolKey(125)
  #expect(session.handle(down))
  #expect(session.index == 1)
  session.query = "beta"
  session.use(0)
  await session.refresh(session.request)
  #expect(session.rows.count == 1)
  session.use(0, expected: ClipVersion(clips[0]))
  #expect(closed == 0 && board.string(forType: .string) == nil)
  let enter = try toolKey(36)
  #expect(session.handle(enter))
  #expect(board.string(forType: .string) == "beta" && closed == 1)
  #expect(!session.handle(enter))
  #expect(model.settings && model.query == "配置")
}

@MainActor @Test func directToolSelectionKeepsGeometryAndRejectsShortScroll() throws {
  _ = NSApplication.shared
  let view = RegionView(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
  view.editingEnabled = true
  view.minimum = 1
  var choices: [RegionAction] = []
  view.action = { rect, action in
    #expect(rect == view.rect)
    choices.append(action)
  }
  defer { view.action = nil }
  view.rect = CGRect(x: 8, y: 8, width: 60, height: 40)
  let bar = try #require(view.subviews.compactMap { $0 as? NSStackView }.first)
  #expect(!bar.isHidden && view.bounds.contains(bar.frame) && !bar.frame.isEmpty)
  view.keyDown(with: try toolKey(1, "s"))
  #expect(choices.isEmpty && view.scrollNotice == "请扩大截图范围")
  view.rect = CGRect(x: 12, y: 150, width: 600, height: 360)
  view.keyDown(with: try toolKey(1, "s"))
  view.keyDown(with: try toolKey(8, "c"))
  view.keyDown(with: try toolKey(31, "o"))
  let qr = try #require(bar.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.tag == RegionAction.qr.rawValue })
  qr.performClick(nil)
  #expect(choices == [.scroll, .copy, .text, .qr])
  view.keyDown(with: try toolKey(36, "\r"))
  #expect(choices.last == .copy)
  let editorKey = try toolKey(14, "e", flags: .command)
  #expect(view.performKeyEquivalent(with: editorKey))
  #expect(choices.last == .annotate)
  view.action = nil
  var confirmed = false
  view.selected = { _ in confirmed = true }
  view.keyDown(with: try toolKey(36, "\r"))
  #expect(confirmed && choices.count == 6)
  view.rect = .zero
  #expect(bar.isHidden)
}

@MainActor @Test func longSelectionUsesPixelBoundsAtBothScales() throws {
  _ = NSApplication.shared
  for scale: CGFloat in [1, 2] {
    let view = RegionView(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
    view.configureLongCapture(scale: scale)
    #expect(view.minimum == 96 / scale)
    var accepted: [CGRect] = []
    view.selected = { accepted.append($0) }
    for pixels: CGFloat in [95, 96] {
      let start = CGPoint(x: 20, y: 20)
      let end = CGPoint(x: 20 + pixels / scale, y: 20 + 96 / scale)
      for (type, location) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseUp, end)] {
        let event = try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
          timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
      }
    }
    #expect(accepted.map { $0.width * scale } == [96])
    view.selected = nil
    view.editingEnabled = true
    view.minimum = 1 / scale
    var count = 0
    view.action = { _, action in if action == .scroll { count += 1 } }
    for (w, h): (CGFloat, CGFloat) in [(95, 96), (96, 95), (96, 96)] {
      view.rect = CGRect(x: 10, y: 10, width: w / scale, height: h / scale)
      view.keyDown(with: try toolKey(1, "s"))
      #expect(count == (min(w,h) < 96 ? 0 : 1))
      #expect((view.scrollNotice == nil) == (min(w,h) == 96))
    }
  }
}

@MainActor @Test func directToolShelfTargetsItsOwnPage() async throws {
  let model = Model()
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data("test".utf8).write(to: file)
  defer { try? FileManager.default.removeItem(at: file) }
  let a = ShelfDeck.Page(name: "A", shelf: Shelf(urls: [file]))
  let b = ShelfDeck.Page(name: "B")
  model.deck = try ShelfDeck(pages: [a,b], selected: b.id)
  var seen: [URL] = []
  model.shelfActionRunner.services.preview = { seen = $0 }
  let refused = model.runShelfAction(.preview, urls: [file], pageID: b.id) { _ in }
  #expect(!refused && seen.isEmpty)
  let accepted = model.runShelfAction(.preview, urls: [file], pageID: a.id) { _ in }
  await model.shelfActionRunner.wait()
  #expect(accepted && seen == [file] && model.deck.selected == b.id)
}

@MainActor @Test func directToolDefaultBindingsRespectRemovalAndConflicts() throws {
  let name = "qiqiao.direct." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let manager = Shortcut(defaults: defaults, reserved: { [] }, registerQuickKey: { _, _, id in
    if id == UInt32(QuickAction.pasteStack.rawValue) { return nil }
    return {}
  }, registerCycleKey: { _, _, _ in {} })
  defer { manager.stop() }
  manager.restore(firstLaunchDefaults: true)
  #expect(manager.cycling && manager.bindings[.bar]?.label == "⌥⌘B")
  #expect(manager.bindings[.area]?.label == "⌥A")
  #expect(manager.bindings[.pasteList]?.label == "⇧⌘V")
  #expect(manager.conflicts[.pasteStack]?.label == "⇧⌘C")
  #expect(QuickAction.menuOrder.sorted { $0.rawValue < $1.rawValue } == QuickAction.allCases)
  manager.setCycling(false)
  for action in [QuickAction.area, .pasteList, .pasteStack, .bar] { manager.remove(action) }
  manager.stop()
  manager.restore(firstLaunchDefaults: true)
  #expect(!manager.cycling && manager.bindings.isEmpty && manager.conflicts.isEmpty)
}

@MainActor @Test func directToolStackPreservesRepeatedCopiesAndStopsWithRecording() async throws {
  let model = Model()
  let board = NSPasteboard.withUniqueName()
  defer { model.record(false); board.releaseGlobally() }
  model.startWatching(board) { ("local.synthetic", "本机样例") }
  model.collectingCopies = true
  for count in 1...2 {
    board.clearContents()
    try #require(board.setString("重复", forType: .string))
    // Count opportunities for the main-actor watcher to run. Parallel UI tests
    // can occupy that actor before its first poll. CopyCadenceTests measures latency.
    for _ in 0..<50 {
      if model.queue.ids.count >= count { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    try #require(model.queue.ids.count == count)
  }
  #expect(model.queue.ids[0] == model.queue.ids[1])
  model.record(false)
  #expect(!model.collectingCopies)
}

@Test func cycleSwipeKeepsTwoFingerScrollingAndStepsOncePerGesture() {
  var swipe = CycleSwipe()
  let right = CGPoint(x: 0.25, y: 0)
  #expect(swipe.update(fingers: 2, center: .zero) == nil)
  #expect(swipe.update(fingers: 2, center: right) == nil)
  #expect(swipe.update(fingers: 3, center: .zero) == nil)
  #expect(swipe.update(fingers: 3, center: CGPoint(x: 0.1, y: 0.35)) == nil)
  #expect(swipe.update(fingers: 3, center: right) == .move(1))
  #expect(swipe.update(fingers: 3, center: .zero) == nil)
  #expect(swipe.update(fingers: 0, center: .zero) == nil)
  #expect(swipe.update(fingers: 4, center: right) == nil)
  #expect(swipe.update(fingers: 4, center: .zero) == .group(-1))
}

@MainActor @Test func pickerPreviewAndQueueNeverWriteWhileBrowsing() async throws {
  let model = Model()
  let clips = ["甲", "乙"].map {
    Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data($0.utf8)]],
      title: $0, source: "unit", size: $0.utf8.count)
  }
  model.history.entries = clips
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let session = PickerSession(model: model, target: nil, copy: { _, _ in Issue.record("unexpected copy"); return nil },
    progress: QueueProgress(board: board, listen: { _ in nil })) {
    Issue.record("unexpected close")
  }
  await session.refresh(session.request)
  let space = try toolKey(49, " ")
  let escape = try toolKey(53)
  #expect(session.handle(space))
  #expect(session.preview == ClipVersion(clips[0]))
  #expect(session.handle(escape))
  #expect(session.preview == nil)
  let add = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
    windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
  #expect(session.handle(add))
  #expect(model.queue.ids == [clips[0].id] && session.index == 1)
  #expect(session.queueMode && board.string(forType: .string) == nil)
  session.filter.pinned = true
  #expect(session.handle(add))
  await session.refresh(session.request)
  #expect(session.rows.isEmpty && model.queue.ids == [clips[0].id])
}

@MainActor @Test func directSelectionDrawsBeforeExportAndEscapeClosesOverlay() throws {
  _ = NSApplication.shared
  let frame = CGRect(x: 0, y: 0, width: 900, height: 500)
  let window = Popup(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
    backing: .buffered, defer: false)
  defer { window.contentView = nil; window.orderOut(nil) }
  let view = RegionView(frame: frame)
  window.contentView = view
  view.editingEnabled = true
  var output: RegionAction?
  view.action = { _, action in output = action }
  view.rect = CGRect(x: 100, y: 100, width: 700, height: 300)
  let bar = try #require(view.subviews.compactMap { $0 as? NSStackView }.first)
  view.layoutSubtreeIfNeeded()
  let buttons = bar.arrangedSubviews.compactMap { $0 as? NSButton }
  func click(_ action: RegionAction) throws {
    let button = try #require(buttons.first { $0.tag == action.rawValue })
    #expect(bar.bounds.contains(button.convert(button.bounds, to: bar)), "\(action) \(bar.bounds) \(button.frame)")
    button.performClick(nil)
  }
  try click(.arrow)
  func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
  }
  view.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 170, y: 370)))
  view.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 450, y: 250)))
  let mark = try #require(view.marks.first)
  #expect(mark.ink == .arrow && mark.points == [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.5, y: 0.5)])
  try click(.scroll)
  #expect(output == nil && view.marks == [mark] && view.scrollNotice != nil)
  #expect(throws: ShotError.changed) { try ShotSelection().transfer(view, action: .scroll) }
  try click(.undo)
  #expect(view.marks.isEmpty && view.scrollNotice == nil)
  let afterUndo = ShotSelection()
  try afterUndo.transfer(view, action: .scroll)
  #expect(!afterUndo.history.hasInkHistory && !afterUndo.history.canRedo)
  try click(.redo)
  view.keyDown(with: try toolKey(1, "s"))
  #expect(view.marks == [mark] && output == nil)
  let proceed = try #require(view.subviews.compactMap { $0 as? NSButton }.first { $0.title.contains("开始长截图") })
  proceed.performClick(nil)
  #expect(output == .scroll && view.marks.isEmpty)
  let afterConfirming = ShotSelection()
  try afterConfirming.transfer(view, action: .scroll)
  #expect(!afterConfirming.history.hasInkHistory && !afterConfirming.history.canUndo)
  try click(.number)
  view.keyDown(with: try toolKey(14, "e", flags: .command))
  #expect(output == .annotate && view.tool == .number)
  try click(.copy)
  #expect(output == .copy)
  var dismissed = 0
  window.dismissAction = { dismissed += 1 }
  window.sendEvent(try toolKey(53))
  #expect(dismissed == 1)
}

@MainActor @Test func pickerRangeAndReadingDoNotChangeClipboard() async throws {
  let model = Model()
  model.history.entries = ["甲", "乙", "丙"].map {
    Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data($0.utf8)]], title: $0, source: "unit", size: 3)
  }
  let session = PickerSession(model: model, target: nil, copy: { _, _ in
    Issue.record("Unexpected copy")
    return nil
  }) {}
  await session.refresh(session.request)
  var states = [Bool]()
  session.resizePreview = { states.append($0) }
  session.togglePreview()
  session.togglePreview()
  #expect(states == [true, false])
  let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
    modifierFlags: [.shift, .function, .numericPad], timestamp: 0, windowNumber: 0, context: nil,
    characters: "\u{f703}", charactersIgnoringModifiers: "\u{f703}", isARepeat: false, keyCode: 124))
  #expect(session.handle(key))
  let range = try #require(session.batch)
  #expect(range.count == 2 && range.contains(session.rows[0]) && range.contains(session.rows[1]))
}

@MainActor @Test func pickerEntryRenameChecksOriginalAndFindsName() async throws {
  let model = Model()
  let session = PickerSession(model: model, target: nil) {}
  let group = ClipBoard(name: "项目", tint: .mint)
  model.history.saveBoard(group)
  session.scope(group.id)
  #expect(session.saveEntry("原始文字", renaming: nil))
  let first = try #require(model.history.entries.first)
  #expect(first.pinned && first.boardID == group.id)
  #expect(session.saveEntry("客户备注", renaming: first))
  #expect(!session.saveEntry("过期操作", renaming: first))
  session.query = "客户备注"
  await session.refresh(session.request)
  #expect(session.rows.first?.plainText == "原始文字")
}

@MainActor @Test func emptyBarStripDismissesWithoutAFieldEditor() throws {
  _ = NSApplication.shared
  let window = Popup(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
    backing: .buffered, defer: false)
  window.navigateResults = { _ in }
  var dismissed = 0
  window.dismissAction = { dismissed += 1 }
  window.sendEvent(try toolKey(53))
  #expect(dismissed == 1)
}

@Test func captureHintFollowsWindowAndToolbarAtScreenEdges() {
  let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
  let frame = CGRect(x: 240, y: 300, width: 640, height: 460)
  #expect(captureHintY(selection: frame, toolbar: nil, dimensionsY: 770, bounds: screen) == 262)
  let bar = CGRect(x: 200, y: 250, width: 720, height: 40)
  #expect(captureHintY(selection: frame, toolbar: bar, dimensionsY: 770, bounds: screen) == 212)
  let low = frame.offsetBy(dx: 0, dy: -296)
  let flipped = bar.offsetBy(dx: 0, dy: 224)
  #expect(captureHintY(selection: low, toolbar: flipped, dimensionsY: 418, bounds: screen) == 522)
}

@MainActor @Test func workspaceCaptureUsesOnlyBoundPhysicalCombination() throws {
  let id = "local.qiqiao.workspace." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: id))
  defer { defaults.removePersistentDomain(forName: id) }
  let manager = Shortcut(defaults: defaults, reserved: { [] }, registerQuickKey: { _,_,_ in {} })
  defer { manager.stop() }
  let a = try toolKey(0, "å", flags: [.option, .capsLock])
  #expect(!manager.matchesAreaKey(a))
  #expect(manager.bind(.area, Chord(modifier: "⌥", letter: "A")) == nil)
  #expect(manager.matchesAreaKey(a))
  let other = try toolKey(0, "a", flags: [.command, .option])
  #expect(!manager.matchesAreaKey(other))
  #expect(manager.bind(.area, Chord(modifier: "⌥⌘", letter: "A")) == nil)
  #expect(!manager.matchesAreaKey(a) && manager.matchesAreaKey(other))
  manager.remove(.area)
  #expect(!manager.matchesAreaKey(other))
}

@MainActor @Test func selectedArrowResizesWithoutAddingInkAndWidthIsUndoable() throws {
  _ = NSApplication.shared
  let frame = CGRect(x: 0, y: 0, width: 900, height: 500)
  let window = Popup(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
    backing: .buffered, defer: false)
  defer { window.contentView = nil; window.orderOut(nil) }
  let view = RegionView(frame: frame)
  window.contentView = view
  view.editingEnabled = true
  view.pixelScale = 2
  view.action = { _, _ in }
  view.rect = CGRect(x: 100, y: 100, width: 700, height: 300)
  let bar = try #require(view.subviews.compactMap { $0 as? NSStackView }.first)
  func click(_ action: RegionAction) throws {
    let button = try #require(bar.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.tag == action.rawValue })
    button.performClick(nil)
  }
  func drag(_ a: CGPoint, _ b: CGPoint) throws {
    for (type, pt) in [(NSEvent.EventType.leftMouseDown, a), (.leftMouseDragged, b), (.leftMouseUp, b)] {
      let event = try #require(NSEvent.mouseEvent(with: type, location: pt, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
      if type == .leftMouseDown { view.mouseDown(with: event) }
      else if type == .leftMouseUp { view.mouseUp(with: event) }
      else { view.mouseDragged(with: event) }
    }
  }
  try click(.arrow)
  let tip = CGPoint(x: 450, y: 250)
  try drag(CGPoint(x: 170, y: 370), tip)
  let first = try #require(view.marks.first)
  #expect(first.strokeReference == 6)
  try drag(tip, CGPoint(x: 660, y: 160))
  #expect(view.marks.count == 1 && view.marks[0].points.last == CGPoint(x: 0.8, y: 0.8))
  let palette = try #require(view.subviews.compactMap { $0 as? NSStackView }.first { $0 !== bar })
  #expect(!palette.isHidden && view.bounds.contains(palette.frame) && !palette.frame.intersects(bar.frame))
  let blue = try #require(palette.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "蓝色" })
  blue.performClick(nil)
  #expect(view.marks[0].pigment == .blue)
  let widths = try #require(palette.arrangedSubviews.compactMap { $0 as? NSSegmentedControl }.first)
  #expect(!widths.isHidden)
  widths.selectedSegment = 2
  _ = widths.sendAction(widths.action, to: widths.target)
  #expect(view.marks[0].weight == 1.7 && view.marks[0].pigment == .blue)
  try click(.undo)
  #expect(view.marks[0].weight == first.weight && view.marks[0].pigment == .blue)
  try click(.undo)
  try click(.undo)
  #expect(view.marks == [first])
  try click(.redo)
  #expect(view.marks[0].points.last == CGPoint(x: 0.8, y: 0.8))
}

@Test func allShapeCornersCanBeDraggedAndClamped() {
  let size = CGSize(width: 400, height: 200)
  for ink in [Ink.box, .ellipse, .redact, .mosaic, .highlight] {
    let mark = Mark(ink: ink, points: [CGPoint(x: 0.75, y: 0.25), CGPoint(x: 0.25, y: 0.75)])
    let handles = mark.handles(in: size)
    #expect(handles.count == 4)
    for (i, point) in handles.enumerated() {
      let handle = mark.handle(at: point, size: size, radius: 8)
      #expect(handle == i)
      let new = mark.adjusted(CGSize(width: 500, height: -300), size: size, handle: handle)
      #expect(new.handles(in: size)[i] == CGPoint(x: 400, y: 0))
      #expect(new.handles(in: size)[i ^ 1] == handles[i ^ 1])
    }
  }
}

@MainActor @Test func regionPaletteTracksToolAndAvoidsMovingMainActions() throws {
  _ = NSApplication.shared
  let view = RegionView(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
  view.editingEnabled = true
  view.action = { _, _ in }
  for y in [12, 230] {
    view.rect = CGRect(x: 100, y: y, width: 660, height: 264)
    let stacks = view.subviews.compactMap { $0 as? NSStackView }
    let bar = try #require(stacks.first)
    let palette = try #require(stacks.last)
    let frame = bar.frame
    for action in [RegionAction.box, .ellipse, .redact, .highlight, .mosaic] {
      let button = try #require(bar.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.tag == action.rawValue })
      button.performClick(nil)
      #expect(bar.frame == frame)
      #expect(palette.isHidden == (action == .mosaic))
      if palette.isHidden { continue }
      let center = button.convert(button.bounds, to: view).midX
      #expect(palette.frame.minX <= center && palette.frame.maxX >= center)
      #expect(view.bounds.contains(palette.frame) && !palette.frame.intersects(frame))
      #expect(palette.arrangedSubviews.compactMap { $0 as? NSButton }.count == Pigment.allCases.count)
      let widths = try #require(palette.arrangedSubviews.compactMap { $0 as? NSSegmentedControl }.first)
      #expect(widths.isHidden == (action == .redact || action == .highlight))
    }
  }
}

@MainActor @Test func regionMosaicShowsIrreversiblePatternDuringDragAndAfterRelease() async throws {
  _ = NSApplication.shared
  let bounds = CGRect(x: 0, y: 0, width: 840, height: 560)
  let display = ShotDisplay(id: 12, frame: bounds, quartz: bounds, scale: 1)
  func makeCanvas(leftDark: Bool) throws -> CGContext {
    let context = try #require(CGContext(data: nil, width: 840, height: 560, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(bounds)
    // The border now supplies the replacement color. Keep the entire public
    // perimeter identical and vary only pixels inside the drag below.
    if leftDark {
      for x in 170..<420 {
        context.setFillColor(gray: x.isMultiple(of: 2) ? 0.4 : 0, alpha: 1)
        context.fill(CGRect(x: x, y: 180, width: 1, height: 180))
      }
    }
    return context
  }
  let c = try makeCanvas(leftDark: true)
  let whiteCanvas = try makeCanvas(leftDark: false)
  let still = SelectionStill(image: try #require(c.makeImage()), canvas: bounds, scale: 1, window: false)
  let whiteStill = SelectionStill(image: try #require(whiteCanvas.makeImage()), canvas: bounds, scale: 1, window: false)
  let window = Popup(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  defer { window.contentView = nil; window.orderOut(nil) }
  let view = RegionView(frame: bounds)
  window.contentView = view
  view.editingEnabled = true
  view.pixelScale = 1
  view.action = { _, _ in }
  view.stillDisplay = display
  view.freeze = { _ in still }
  view.rect = CGRect(x: 140, y: 140, width: 560, height: 280)
  _ = try await view.stillTask?.value
  view.keyDown(with: try toolKey(22, "6"))
  #expect(view.tool == .mosaic)
  func draw(_ type: NSEvent.EventType, _ x: Int, _ y: Int) throws {
    let e = try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [],
      timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    switch type {
    case .leftMouseDown: view.mouseDown(with: e)
    case .leftMouseDragged: view.mouseDragged(with: e)
    default: view.mouseUp(with: e)
    }
  }
  func check(_ bitmap: NSBitmapImageRep, offset: Int) throws {
    let tile = ImageTools.safeMosaicTileSize(for: view.rect.size)
    // Match drawMarks's top-left origin coordinate space: local y = rect.maxY - viewY.
    // Note: NSBitmapImageRep.colorAt uses top-left origin on both view and export bitmaps.
    let topLeftOriginY = offset == 0 ? 560 - 420 : 0
    let originX = offset == 0 ? 140 : 0
    var seen = Set<Int>()
    for localRow in stride(from: 64, to: 180, by: tile) {
      let tileTop = (localRow / tile) * tile
      for localCol in stride(from: 60, to: 480, by: tile) {
        let tileLeft = (localCol / tile) * tile
        let x1 = originX + tileLeft + 1
        let y1 = topLeftOriginY + tileTop + 1
        let x2 = originX + tileLeft + tile - 2
        let y2 = topLeftOriginY + tileTop + tile - 2
        let sampleA = try #require(bitmap.colorAt(x: x1, y: y1))
        let sampleB = try #require(bitmap.colorAt(x: x2, y: y2))
        #expect(sampleA.alphaComponent == 1 && sampleB.alphaComponent == 1)
        #expect(sampleA.redComponent > 0.87)
        #expect(abs(sampleA.redComponent - sampleB.redComponent) < 0.01)
        seen.insert(Int((sampleA.redComponent * 255).rounded()))
      }
    }
    #expect(seen.count >= 4)
  }
  try draw(.leftMouseDown, 170, 360)
  for type in [NSEvent.EventType.leftMouseDragged, .leftMouseUp] {
    try draw(type, 650, 180)
    let surface = try makeCanvas(leftDark: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: surface, flipped: false)
    view.draw(bounds)
    NSGraphicsContext.restoreGraphicsState()
    try check(NSBitmapImageRep(cgImage: #require(surface.makeImage())), offset: 0)
  }
  let crop = try await still.output(ShotArea(view.rect, on: display), marked: true)
  let whiteCrop = try await whiteStill.output(ShotArea(view.rect, on: display), marked: true)
  let darkExport = try #require(Flatten.image(crop, marks: view.marks))
  let whiteExport = try #require(Flatten.image(whiteCrop, marks: view.marks))
  try check(NSBitmapImageRep(cgImage: darkExport), offset: 140)
  let darkBytes = try #require(darkExport.dataProvider?.data) as Data
  let whiteBytes = try #require(whiteExport.dataProvider?.data) as Data
  #expect(darkBytes == whiteBytes)
  let darkRep = NSBitmapImageRep(cgImage: darkExport)
  let whiteRep = NSBitmapImageRep(cgImage: whiteExport)
  for y in 200..<340 {
    for x in 170..<650 {
      let a = try #require(darkRep.colorAt(x: x - 140, y: y - 140))
      let b = try #require(whiteRep.colorAt(x: x - 140, y: y - 140))
      #expect(abs(a.redComponent - b.redComponent) < 0.001)
      #expect(abs(a.greenComponent - b.greenComponent) < 0.001)
      #expect(abs(a.blueComponent - b.blueComponent) < 0.001)
    }
  }
  view.discardStill()
}

@MainActor @Test func regionEyedropperCopiesFrozenPixelWithoutClosingSelection() async throws {
  _ = NSApplication.shared
  let bounds = CGRect(x: 0, y: 0, width: 900, height: 560)
  let display = ShotDisplay(id: 12, frame: bounds, quartz: bounds, scale: 1)
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let c = try #require(CGContext(data: nil, width: 900, height: 560, bitsPerComponent: 8,
    bytesPerRow: 0, space: space,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  c.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
  c.fill(CGRect(x: 340, y: 190, width: 20, height: 20))
  let still = SelectionStill(image: try #require(c.makeImage()), canvas: bounds, scale: 1, window: false)
  let window = Popup(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally(); window.contentView = nil; window.orderOut(nil) }
  let view = RegionView(frame: bounds)
  window.contentView = view
  view.editingEnabled = true
  view.action = { _, _ in Issue.record("取色不应关闭选区") }
  view.cancelled = { Issue.record("应只退出取色") }
  view.colorBoard = { board }
  view.stillDisplay = display
  view.freeze = { _ in still }
  let rect = CGRect(x: 100, y: 90, width: 620, height: 300)
  view.rect = rect
  _ = try await view.stillTask?.value
  view.keyDown(with: try toolKey(34, "i"))
  #expect(view.selectionHint.contains("退出取色"))
  view.keyDown(with: try toolKey(53))
  #expect(!view.selectionHint.contains("退出取色"))
  let bar = try #require(view.subviews.compactMap { $0 as? NSStackView }.first)
  let button = try #require(bar.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.tag == RegionAction.eyedropper.rawValue })
  button.performClick(nil)
  view.mouseDown(with: try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 350, y: 200),
    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
  #expect(board.string(forType: .string) == "#FF0000")
  #expect(view.rect == rect && !bar.isHidden)
}

@MainActor @Test func pickerPromotesChosenRecordEvenWhenCopyFails() async throws {
  _ = NSApplication.shared
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model()
  let clips = ["one", "two", "three"].map {
    Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data($0.utf8)]],
      title: $0, source: "fixture", size: $0.utf8.count)
  }
  var image = Clip(parts: [[NSPasteboard.PasteboardType.png.rawValue: Data([1,2])]],
    title: "image", source: "fixture", size: 2)
  image.nickname = "样图"
  image.starred = true
  model.history.entries = clips + [image]
  model.queue.enqueue(contentsOf: [clips[1].id, image.id])
  let queue = model.queue.ids
  func picker() -> PickerSession {
    PickerSession(model: model, target: nil, copy: {
      model.writeForPaste($0, format: $1, to: board)
    }, close: {})
  }
  let first = picker()
  await first.refresh(first.request)
  first.select(image)
  #expect(model.history.entries.first?.id == clips[0].id)
  let before = board.changeCount
  first.use(3, expected: ClipVersion(image), plain: true)
  #expect(first.active && board.changeCount == before)
  await first.refresh(first.request)
  #expect(first.index == 0 && first.rows.first?.id == image.id)
  #expect(first.message == model.note && !first.message.isEmpty)
  #expect(first.rows.first?.nickname == "样图" && first.rows.first?.starred == true)
  #expect(first.rows.first?.created == image.created)
  first.use(2, expected: ClipVersion(clips[1]), copyOnly: true)
  #expect(board.string(forType: .string) == "two")
  let second = picker()
  await second.refresh(second.request)
  #expect(second.rows.map(\.id) == [clips[1].id, image.id, clips[0].id, clips[2].id])
  let generation = model.historyGeneration
  second.use(0)
  #expect(model.historyGeneration == generation)
  #expect(model.queue.ids == queue)
}

@MainActor @Test func pickerRenameStaysInlineAndKeepsOrder() async throws {
  _ = NSApplication.shared
  let model = Model()
  let clips = ["first", "second"].map {
    Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data($0.utf8)]],
      title: $0, source: "fixture", size: $0.utf8.count)
  }
  model.history.entries = clips
  let session = PickerSession(model: model, target: nil, copy: { _,_ in
    Issue.record("unexpected copy while renaming"); return nil
  }, close: {})
  var expanded = false
  session.resizePreview = { if $0 { expanded = true } }
  for cards in [true, false] {
    session.cards = cards
    await session.refresh(session.request)
    session.beginWork("r", item: clips[1])
    let draft = try #require(session.renaming)
    #expect(!expanded && draft.source.id == clips[1].id)
    session.use(0)
    #expect(!session.saveEntry(String(repeating: "字", count: 81), renaming: draft.source))
    #expect(session.handle(try toolKey(53)))
    #expect(session.renaming == nil && model.history.entries[1].nickname == nil)
  }
  session.beginWork("r", item: clips[1])
  #expect(session.saveEntry("新名称", renaming: clips[1]))
  #expect(session.renaming == nil && model.history.entries[1].nickname == "新名称")
  #expect(model.history.entries.map(\.id) == clips.map(\.id))
  #expect(model.history.entries[1].parts == clips[1].parts)
}

@MainActor @Test func clipboardHistoryAndQueueShareRecordsWithoutImplicitEnqueue() async throws {
  let model = Model()
  let clips = ["first", "second"].map {
    Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data($0.utf8)]],
      title: $0, source: "unit", size: $0.utf8.count)
  }
  model.history.entries = clips
  var copies = 0
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let session = PickerSession(model: model, target: nil, copy: { _, _ in copies += 1; return 1 },
    progress: QueueProgress(board: board, listen: { _ in nil })) {}
  await session.refresh(session.request)
  try #require(session.rows.map(\.id) == clips.map(\.id))
  session.setQueueMode(true)
  #expect(model.queue.ids.isEmpty)
  session.use(1)
  session.use(0)
  session.use(1)
  #expect(copies == 0 && session.active)
  #expect(model.queue.ids == [clips[1].id, clips[0].id, clips[1].id])
  session.setQueueMode(false)
  #expect(!model.collectingCopies && !session.progress.active)
  model.history.entries = [clips[0]]
  #expect(model.queue.ids == [clips[0].id])
  await session.refresh(session.request)
  session.use(0)
  #expect(copies == 1 && !session.active)
  #expect(Feature.search("剪贴板历史").first?.shortcutAction == .pasteList)
  #expect(Feature.search("粘贴队列").first?.shortcutAction == .pasteStack)
}

@MainActor @Test func mouseSettingsStayInWorkspace() {
  for id in ["mouse.axis", "mouse.compatibility", "mouse.extras"] {
    guard let feature = Feature.directory.first(where: { $0.id == id }),
      case .settings(.mouse) = feature.route else {
      Issue.record("Missing in-window destination for \(id)")
      continue
    }
    #expect(feature.target == (id == "mouse.axis" ? .scrolling : .mouseOptions))
    #expect(feature.canReturn)
  }
}

@MainActor @Test func fourSelectionsWaitForStartAndAdvanceInOrder() async throws {
  _ = NSApplication.shared
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.setString("old", forType: .string)
  let model = Model()
  let clips = ["A", "B", "C", "D"].map {
    Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data($0.utf8)]],
      title: $0, source: "unit", size: 1)
  }
  model.history.entries = clips
  var paste: (@MainActor () -> Void)?
  let progress = QueueProgress(board: board, listen: { callback in
    paste = callback
    return { paste = nil }
  }, focus: { { true } })
  let session = PickerSession(model: model, target: nil, progress: progress) {}
  await session.refresh(session.request)
  session.setQueueMode(true)
  #expect(board.string(forType: .string) == "old")
  let order = [2, 1, 3, 0]
  session.click(clips[0])
  session.click(clips[0])
  #expect(model.queue.ids.isEmpty)
  session.cards = true
  let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
    timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
    isARepeat: false, keyCode: 36))
  let second = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
    timestamp: 0, windowNumber: 0, context: nil, characters: "2", charactersIgnoringModifiers: "2",
    isARepeat: false, keyCode: 19))
  #expect(session.handle(enter))
  #expect(model.queue.ids.isEmpty && !session.executing)
  #expect(session.handle(second))
  #expect(model.queue.ids == [clips[1].id])
  #expect(session.handle(second))
  #expect(model.queue.ids.isEmpty && session.batch == nil)
  for i in order { session.click(clips[i]) }
  #expect(board.string(forType: .string) == "old" && !progress.active && paste == nil)
  session.startQueue()
  #expect(session.executing)
  progress.pause()
  #expect(!progress.active && paste == nil && progress.pauseReason != nil)
  board.clearContents()
  board.setString("other", forType: .string)
  progress.reconcile(model)
  #expect(model.queue.prepared == nil && model.queue.completed.isEmpty)
  #expect(progress.pauseReason?.contains("剪贴板") == true)
  progress.resume(model)
  #expect(progress.active && progress.pauseReason == nil)
  board.clearContents()
  board.setString("outside", forType: .string)
  progress.reconcile(model)
  #expect(!progress.active && model.queue.prepared == nil && paste == nil)
  #expect(board.string(forType: .string) == "outside")
  progress.resume(model)
  #expect(model.history.entries.map(\.id) == clips.map(\.id))
  for i in order {
    try #require(board.string(forType: .string) == clips[i].title)
    try #require(progress.active && paste != nil)
    let step = model.queue.completed.count
    paste?()
    // The 85 ms debounce begins when the scheduled MainActor task can start.
    // Wait for its acknowledgement, even while other AppKit tests are rendering.
    let deadline = ContinuousClock.now + .seconds(3)
    while model.queue.completed.count == step, progress.active, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(15))
    }
    try #require(model.queue.completed.count == step + 1)
  }
  #expect(model.queue.ids.isEmpty && model.queue.completed == order.map { clips[$0].id })
  #expect(!progress.active && paste == nil)
  session.editQueue()
  model.queue = PasteQueue()
  session.use(0)
  session.use(1)
  let revision = model.queue.revision
  model.queue.move(from: 1, to: 0, expected: revision)
  model.queue.move(from: 0, to: 1, expected: revision)
  #expect(model.queue.ids == [clips[1].id, clips[0].id])
  #expect(board.string(forType: .string) == "A")
  session.startQueue()
  #expect(board.string(forType: .string) == "B")
  paste?()
  session.setQueueMode(false)
  try await Task.sleep(for: .milliseconds(230))
  #expect(model.queue.ids.count == 2 && paste == nil)
  model.queue = PasteQueue()
  session.setQueueMode(true)
  session.use(0)
  session.use(1)
  session.startQueue()
  paste?()
  board.clearContents()
  board.setString("external", forType: .string)
  let deadline = ContinuousClock.now + .seconds(3)
  while progress.active, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(15))
  }
  #expect(!progress.active && board.string(forType: .string) == "external")
  #expect(model.queue.ids == [clips[0].id, clips[1].id])
}

@MainActor @Test func queueKeepsBottomFreeOnEitherDisplay() {
  for screen in [CGRect(x: -1440, y: -190, width: 1440, height: 850),
                 CGRect(x: 0, y: 60, width: 1920, height: 990)] {
    let item = Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data("demo".utf8)]],
      title: "demo", source: "unit", size: 4)
    let size = CGSize(width: 780, height: 304)
    let full = ClipPicker.placement(in: screen, size: size, top: true)
    let mini = ClipPicker.placement(in: screen, size: size, top: true, queueCount: 12)
    let preview = ClipPicker.previewFrame(item, above: full, in: screen, below: true)
    let input = CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: 260)
    #expect(mini.height == 288)
    #expect(screen.contains(full) && screen.contains(mini) && screen.contains(preview))
    #expect(!full.intersects(input) && !mini.intersects(input))
    #expect(preview.height > 0 && preview.maxY < full.minY)
  }
}
