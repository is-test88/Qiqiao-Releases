import SwiftUI
import Testing

@testable import Qiqiao

private func workflowImage(secret: CGFloat = 0) throws -> CGImage {
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let canvas = try #require(CGContext(data: nil, width: 240, height: 120, bitsPerComponent: 8,
    bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  canvas.translateBy(x: 0, y: 120)
  canvas.scaleBy(x: 1, y: -1)
  canvas.setFillColor(gray: 1, alpha: 1)
  canvas.fill(CGRect(x: 0, y: 0, width: 240, height: 120))
  canvas.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
  canvas.fill(CGRect(x: 24, y: 12, width: 6, height: 6))
  canvas.setFillColor(gray: secret, alpha: 1)
  canvas.fill(CGRect(x: 60, y: 24, width: 60, height: 48))
  return try #require(canvas.makeImage())
}

private func workflowCrop() -> MarkHistory {
  var history = MarkHistory()
  history.change {
    $0.append(Mark(ink: .mosaic, points: [CGPoint(x: 0.25, y: 0.2), CGPoint(x: 0.5, y: 0.6)]))
  }
  history.reframe(from: CGRect(x: 0, y: 0, width: 240, height: 120),
                  to: CGRect(x: 24, y: 12, width: 180, height: 84))
  return history
}

@Test func editorCroppedMaskSurvivesUndoAndNeverDependsOnHiddenPixels() async throws {
  var history = workflowCrop()
  let original = try workflowImage()
  let crop = EditorCrop(original, rect: history.crop)
  let handle = try #require(RegionGrid.handles(crop.rect).first { $0.x == -1 && $0.y == 1 })
  #expect(crop.resized(handle, by: CGPoint(x: -100, y: 100)) == CGRect(x: 0, y: 0, width: 204, height: 96))
  #expect(crop.frame(in: CGSize(width: 120, height: 60)) == CGRect(x: 12, y: 6, width: 90, height: 42))
  #expect(EditorCrop(original, rect: CGRect(x: -1, y: 0, width: 10, height: 20)).visible == nil)
  let visible = try #require(crop.visible)
  let pixel = try #require(EditorColor.sample(visible, at: CGPoint(x: 1, y: 1), in: crop.rect.size, marks: []))
  #expect(pixel == EditorColor(red: 255, green: 0, blue: 0, alpha: 255))
  let first = try await EditorExport.encode(visible, marks: history.marks, options: ShelfImages())
  history.undo()
  #expect(history.crop == nil)
  history.redo()
  let other = try #require(EditorCrop(try workflowImage(secret: 1), rect: history.crop).visible)
  let second = try await EditorExport.encode(other, marks: history.marks, options: ShelfImages())
  #expect(first == second)
  let result = try #require(NSBitmapImageRep(data: first))
  #expect(result.pixelsWide == 180 && result.pixelsHigh == 84)
}

@MainActor @Test func shotDualRetriesOnlyTheFailedSideAndProtectsNewClipboardContents() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let png = try await EditorExport.encode(workflowImage(), marks: [], options: ShelfImages())
  let delivery = ShotDualDelivery(png: png)
  var saves = 0
  let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
  defer { try? FileManager.default.removeItem(at: file) }
  let save: ShotDualDelivery.Save = { bytes in
    saves += 1
    try bytes.write(to: file, options: .withoutOverwriting)
    board.clearContents()
    try #require(board.setString("newer", forType: .string))
    return file
  }
  await delivery.deliver(save: save, clipboard: ShotClipboard(board))
  #expect(delivery.file == file && delivery.copy == .changed)
  #expect(board.string(forType: .string) == "newer")
  let previousReview = ShotClipboard(board)
  board.clearContents()
  try #require(board.setString("newest", forType: .string))
  await delivery.deliver(save: save, clipboard: previousReview)
  #expect(saves == 1 && delivery.copy == .changed)
  #expect(board.string(forType: .string) == "newest")
  await delivery.deliver(save: save, clipboard: ShotClipboard(board))
  try #require(delivery.complete && saves == 1)
  let bytes = try Data(contentsOf: file)
  #expect(board.data(forType: .png) == bytes && bytes == png)
  let revision = board.changeCount
  await delivery.deliver(save: save, clipboard: ShotClipboard(board))
  #expect(saves == 1 && board.changeCount == revision)

  let second = ShotDualDelivery(png: png)
  await second.deliver(save: { _ in throw CocoaError(.fileWriteOutOfSpace) }, clipboard: ShotClipboard(board))
  #expect(second.copy == .copied && second.file == nil)
  board.clearContents()
  try #require(board.setString("keep on save retry", forType: .string))
  let lastChange = board.changeCount
  await second.deliver(save: { bytes in
    #expect(bytes == png)
    return file
  }, clipboard: ShotClipboard(board))
  #expect(second.complete && board.changeCount == lastChange)
  #expect(board.string(forType: .string) == "keep on save retry")
}

@MainActor @Test func shotDualCancelAndLateCancelRespectPublishedFile() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let original = board.changeCount
  let data = try await EditorExport.encode(workflowImage(), marks: [], options: ShelfImages())
  let delivery = ShotDualDelivery(png: data)
  await delivery.deliver(save: { _ in throw CancellationError() }, clipboard: ShotClipboard(board))
  #expect(delivery.file == nil && delivery.copy == nil && board.changeCount == original)
  let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
  defer { try? FileManager.default.removeItem(at: file) }
  await Task {
    await delivery.deliver(save: { bytes in
      try bytes.write(to: file, options: .withoutOverwriting)
      withUnsafeCurrentTask { $0?.cancel() }
      return file
    }, clipboard: ShotClipboard(board))
  }.value
  #expect(delivery.file == file && delivery.copy == nil && board.changeCount == original)
  await delivery.deliver(save: { _ in
    Issue.record("不应再次写入已成功的文件")
    return file
  }, clipboard: ShotClipboard(board))
  #expect(delivery.complete && board.data(forType: .png) == data)
}

@Test func markStrokeRebuildsMovingAndDrawingPreviewsFromTheSameOrigin() throws {
  let size = CGSize(width: 240, height: 120)
  let start = CGPoint(x: 120, y: 60)
  let end = CGPoint(x: 170, y: 82)
  let mark = Mark(ink: .ellipse, points: [CGPoint(x: 0.5, y: 0.5)])
  var stroke = MarkStroke(mark, at: start, pixelsPerPoint: 2)
  stroke.update(end, size: size, constrained: false)
  let free = stroke.live
  stroke.update(end, size: size, constrained: true)
  let square = stroke.live.bounds(size)
  #expect(abs(square.width - square.height) < 0.0001)
  stroke.update(end, size: size, constrained: false)
  #expect(stroke.live == free && stroke.source == mark)
  var copy = MarkStroke(free, at: start, pixelsPerPoint: 1, moving: true, duplicate: true, handle: 0)
  copy.update(end, size: size, constrained: true)
  #expect(copy.source == free && copy.live.points.map(\.y) == free.points.map(\.y))
  #expect(copy.live.points != free.points && copy.live.style == free.style)
  copy.update(start, size: size, constrained: false)
  #expect(copy.clicked && copy.live == free)
}

// Real editor controls, with a hidden host, an isolated directory and an
// independent pasteboard. Events go to this view only, never the active app.
@MainActor private final class WorkflowHost {
  let panel: EditorWindow
  let board = NSPasteboard.withUniqueName()
  private let id = UUID().uuidString
  private let defaults: UserDefaults
  let folder: URL
  var completed: [ShotCompletion?] = []
  var clipboardRequests = 0

  init(history: MarkHistory = MarkHistory(), tool: Ink = .redact, prepareQuickSave: Bool = true,
       collect: (@MainActor (Data) async throws -> Void)? = nil) async throws {
    _ = NSApplication.shared
    panel = EditorWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 620),
      styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
    defaults = try #require(UserDefaults(suiteName: id))
    folder = URL.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let quick = QuickDestination(defaults: defaults, read: { Issue.record("不应读取用户目录"); return nil },
                                 replace: { _ in Issue.record("不应写入用户设置") })
    if prepareQuickSave {
      try await quick.set(QuickLocation(name: "样本", bookmark: QuickFolder.bookmark(folder)), remember: false)
    }
    let board = self.board
    let editor = Editor(image: try workflowImage(), pins: PinBoard(), reading: EditorReading(),
      quick: quick, activity: panel.activity, optionHeld: { false }, filenameDefaults: defaults,
      copyBoard: { [weak self] in self?.clipboardRequests += 1; return board },
      history: history, collect: collect, tool: tool) { [weak self] result, _ in
        self?.completed.append(result)
      }
    panel.isReleasedWhenClosed = false
    panel.alphaValue = 0
    panel.contentView = NSHostingView(rootView: editor)
    try await until { self.canvas != nil && self.overlay != nil }
  }

  func close() {
    panel.finish()
    panel.contentView = nil
    board.releaseGlobally()
    try? FileManager.default.removeItem(at: folder)
    defaults.removePersistentDomain(forName: id)
  }

  func until(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    repeat {
      panel.contentView?.layoutSubtreeIfNeeded()
      if condition() { return }
      try await Task.sleep(for: .milliseconds(20))
    } while ContinuousClock.now < deadline
    try #require(condition(), "编辑器等待超时")
  }

  private func child<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
    guard let view else { return nil }
    if let match = view as? T { return match }
    for subview in view.subviews {
      if let match = child(type, in: subview) { return match }
    }
    return nil
  }

  var canvas: EditorCanvasInput.Surface? { child(EditorCanvasInput.Surface.self, in: panel.contentView) }
  var overlay: EditorPointerSurface? {
    child(EditorPointerSurface.Surface.self, in: panel.contentView)?.overlay
  }

  func event(_ code: CGKeyCode, flags: CGEventFlags = [], down: Bool = true) throws -> NSEvent {
    let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down))
    key.flags = flags
    return try #require(NSEvent(cgEvent: key))
  }

  func shortcut(_ code: CGKeyCode, flags: CGEventFlags = []) async throws {
    let key = try event(code, flags: flags)
    try await until { self.panel.performKeyEquivalent(with: key) }
  }

  func point(_ phase: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat,
             flags: NSEvent.ModifierFlags = [], clicks: Int = 1) throws {
    let surface = try #require(canvas)
    try #require(surface.bounds.width > 0 && surface.bounds.height > 0)
    let point = CGPoint(x: x * surface.bounds.width / 240, y: (120 - y) * surface.bounds.height / 120)
    let event = try #require(NSEvent.mouseEvent(with: phase, location: surface.convert(point, to: nil),
      modifierFlags: flags, timestamp: 0, windowNumber: panel.windowNumber, context: nil,
      eventNumber: 1, clickCount: clicks, pressure: 1))
    switch phase {
    case .leftMouseDown: surface.mouseDown(with: event)
    case .leftMouseDragged: surface.mouseDragged(with: event)
    case .leftMouseUp: surface.mouseUp(with: event)
    case .mouseMoved: surface.mouseMoved(with: event)
    default: Issue.record("测试事件类型无效")
    }
  }
}

@MainActor @Test func editorCommandReturnWritesOneCroppedPNGToBothDestinations() async throws {
  let host = try await WorkflowHost(history: workflowCrop())
  defer { host.close() }
  try await host.shortcut(36, flags: .maskCommand)
  try await host.until { host.panel.activity.progress == nil && !host.completed.isEmpty }
  #expect(host.completed == [.copied])
  let files = try FileManager.default.contentsOfDirectory(at: host.folder, includingPropertiesForKeys: nil)
  try #require(files.count == 1)
  let bytes = try Data(contentsOf: files[0])
  #expect(bytes == host.board.data(forType: .png))
  let rep = try #require(NSBitmapImageRep(data: bytes))
  #expect(rep.pixelsWide == 180 && rep.pixelsHigh == 84)
}

@MainActor @Test func editorOptionReturnKeepsCropUndoAndRegularReturnStillFinishes() async throws {
  let host = try await WorkflowHost(history: workflowCrop())
  defer { host.close() }
  try await host.shortcut(36, flags: .maskAlternate)
  try await host.until { host.panel.activity.progress == nil && host.board.data(forType: .png) != nil }
  #expect(host.completed.isEmpty)
  let cropped = try #require(host.board.data(forType: .png))
  #expect(NSBitmapImageRep(data: cropped)?.pixelsWide == 180)
  try await host.shortcut(6, flags: .maskCommand)
  try await host.until { host.overlay?.original.width == 240 }
  try await host.shortcut(36)
  try await host.until { host.completed == [.copied] }
  let original = try #require(host.board.data(forType: .png))
  #expect(NSBitmapImageRep(data: original)?.pixelsWide == 240)
  #expect(host.clipboardRequests == 2)
}

@MainActor @Test func editorCollectRejectedOnceKeepsMasksAndNeverRequestsClipboard() async throws {
  var received: [Data] = []
  let host = try await WorkflowHost(history: workflowCrop()) { png in
    received.append(png)
    if received.count == 1 { throw CocoaError(.fileWriteOutOfSpace) }
  }
  defer { host.close() }
  host.board.clearContents()
  try #require(host.board.setString("retain", forType: .string))
  let before = host.board.changeCount
  try await host.shortcut(36)
  try await host.until { received.count == 1 && host.panel.activity.progress == nil }
  #expect(host.completed.isEmpty && host.overlay?.marks.first?.ink == .mosaic)
  #expect(host.panel.activity.collectionFailed && host.clipboardRequests == 0)
  try await host.shortcut(36)
  try await host.until { host.completed.count == 1 }
  try #require(received.count == 2)
  #expect(!host.panel.activity.collectionFailed)
  #expect(received[0] == received[1] && host.completed[0] == nil)
  #expect(NSBitmapImageRep(data: received[0])?.pixelsWide == 180)
  #expect(host.clipboardRequests == 0 && host.board.changeCount == before)
  #expect(host.board.string(forType: .string) == "retain")
}

@MainActor @Test func editorCanvasKeyboardAndDragRespectCropPolylineAndFocus() async throws {
  let host = try await WorkflowHost(tool: .line, prepareQuickSave: false)
  defer { host.close() }
  let canvas = try #require(host.canvas)
  let dimensions = canvas.bounds
  let space = try host.event(49)
  #expect(canvas.handle(space))
  try await host.until { canvas.input?.edges == false }
  #expect(canvas.bounds == dimensions)
  let released = try host.event(49, down: false)
  #expect(canvas.handle(released))
  try await host.until { canvas.input?.edges == true }
  let left = try host.event(123, flags: [.maskCommand, .maskShift])
  #expect(canvas.handle(left))
  try await host.until { host.overlay?.original.width == 239 }
  let expand = try host.event(123, flags: .maskCommand)
  #expect(canvas.handle(expand))
  try await host.until { host.overlay?.original.width == 240 }
  for point in [(40, 20), (120, 20), (120, 100)] {
    try host.point(.leftMouseDown, CGFloat(point.0), CGFloat(point.1))
    try host.point(.leftMouseUp, CGFloat(point.0), CGFloat(point.1))
  }
  try await host.until { host.overlay?.live?.points.count == 3 }
  let back = try host.event(51)
  #expect(canvas.handle(back))
  try await host.until { host.overlay?.live?.points.count == 2 }
  try host.point(.mouseMoved, 124, 90, flags: .shift)
  try await host.until { host.overlay?.live?.points.count == 3 }
  let preview = try #require(host.overlay?.live)
  #expect(preview.points[1].x == preview.points[2].x)
  try host.point(.leftMouseDown, 124, 90, flags: .shift)
  try host.point(.leftMouseUp, 124, 90, flags: .shift)
  let enter = try host.event(36)
  #expect(canvas.handle(enter))
  try await host.until { host.overlay?.marks.count == 1 }
  #expect(host.overlay?.marks.first == preview && host.overlay?.selected == 0 && host.clipboardRequests == 0)
  try await host.shortcut(6, flags: .maskCommand)
  try await host.until { host.overlay?.marks.isEmpty == true }
  try host.point(.leftMouseDown, 50, 25)
  try host.point(.leftMouseDragged, 121, 68)
  try host.point(.leftMouseUp, 121, 68, flags: .shift)
  try await host.until { host.overlay?.marks.count == 1 }
  let straight = try #require(host.overlay?.marks.first)
  #expect(straight.points.count == 2 && straight.points.first?.y == straight.points.last?.y)
}

@MainActor @Test func editorDuplicateKeepsOriginalThroughShiftChangesAndOneUndo() async throws {
  let original = Mark(ink: .box, points: [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.5, y: 0.5)],
                      pigment: .blue, weight: 1.7, opacity: 75)
  var history = MarkHistory()
  history.change { $0.append(original) }
  let host = try await WorkflowHost(history: history)
  defer { host.close() }
  try await host.shortcut(9) // V
  let canvas = try #require(host.canvas)
  try host.point(.leftMouseDown, 90, 30, flags: .option)
  try host.point(.leftMouseDragged, 135, 42, flags: .option)
  try await host.until { host.overlay?.duplicating == true && host.overlay?.live != nil }
  let free = try #require(host.overlay?.live)
  #expect(free.points.first?.y != original.points.first?.y && host.overlay?.marks == [original])
  let shift = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 56, keyDown: true))
  shift.type = .flagsChanged
  shift.flags = .maskShift
  let down = try #require(NSEvent(cgEvent: shift))
  _ = canvas.handle(down)
  try await host.until { host.overlay?.live?.points.first?.y == original.points.first?.y }
  shift.flags = []
  let released = try #require(NSEvent(cgEvent: shift))
  _ = canvas.handle(released)
  try await host.until { host.overlay?.live == free }
  // Releasing Option before mouse-up must never turn a copy into a move.
  try host.point(.leftMouseUp, 135, 42, flags: .shift)
  try await host.until { host.overlay?.marks.count == 2 }
  let copy = try #require(host.overlay?.marks.last)
  #expect(copy.style == original.style && copy.points.map(\.y) == original.points.map(\.y))
  #expect(copy.points != original.points && host.overlay?.marks.first == original)
  #expect(host.overlay?.selected == 1)
  try await host.shortcut(36, flags: .maskAlternate)
  try await host.until { host.board.data(forType: .png) != nil && host.panel.activity.progress == nil }
  #expect(host.overlay?.selected == 1 && host.completed.isEmpty)
  try await host.shortcut(6, flags: .maskCommand)
  try await host.until { host.overlay?.marks == [original] }
  try await host.shortcut(6, flags: [.maskCommand, .maskShift])
  try await host.until { host.overlay?.marks == [original, copy] }
}

@MainActor @Test func editorCropDragCanBeCancelledAndTextEditingOwnsSpaceAndArrows() async throws {
  let host = try await WorkflowHost()
  defer { host.close() }
  let canvas = try #require(host.canvas)
  let field = NSTextView(frame: CGRect(x: 4, y: 4, width: 80, height: 24))
  canvas.addSubview(field)
  try #require(host.panel.makeFirstResponder(field))
  let space = try host.event(49)
  let shrink = try host.event(124, flags: [.maskCommand, .maskShift])
  #expect(!canvas.handle(space) && !canvas.handle(shrink))
  #expect(canvas.input?.edges == true && host.overlay?.original.width == 240)
  try #require(host.panel.makeFirstResponder(canvas))
  field.removeFromSuperview()
  try host.point(.leftMouseDown, 0.5, 60)
  try host.point(.leftMouseDragged, 24.5, 60)
  try await host.until { host.overlay?.original.width == 216 }
  let escape = try host.event(53)
  #expect(canvas.handle(escape))
  try host.point(.leftMouseUp, 48.5, 60)
  try await host.until { host.overlay?.original.width == 240 }
  try host.point(.leftMouseDown, 0.5, 60)
  try host.point(.leftMouseDragged, 8.5, 60)
  try host.point(.leftMouseUp, 24.5, 60)
  try await host.until { host.overlay?.original.width == 216 }
  try await host.shortcut(6, flags: .maskCommand)
  try await host.until { host.overlay?.original.width == 240 }
  #expect(host.completed.isEmpty && host.clipboardRequests == 0)
}

@MainActor @Test func editorFreshStrokeIsAdjustableWithoutSwitchingToSelection() async throws {
  let host = try await WorkflowHost(tool: .pen, prepareQuickSave: false)
  defer { host.close() }
  for (index, y) in [CGFloat(28), 76].enumerated() {
    try host.point(.leftMouseDown, 40, y)
    try host.point(.leftMouseDragged, 120, y)
    try host.point(.leftMouseUp, 175, y)
    try await host.until { host.overlay?.marks.count == index + 1 }
    #expect(host.overlay?.selected == index)
  }
  let marks = try #require(host.overlay?.marks)
  #expect(marks[0].style == marks[1].style && marks.allSatisfy { $0.ink == .pen })
  try await host.shortcut(9) // V
  try await host.until { host.overlay?.selected == nil }
  try host.point(.leftMouseDown, 52, 52)
  try host.point(.leftMouseDragged, 90, 52)
  try host.point(.leftMouseUp, 135, 52)
  try await host.shortcut(6, flags: .maskCommand)
  try await host.until { host.overlay?.marks == [marks[0]] }
  try await host.shortcut(6, flags: [.maskCommand, .maskShift])
  try await host.until { host.overlay?.marks == marks }
  #expect(host.completed.isEmpty && host.clipboardRequests == 0)
}
