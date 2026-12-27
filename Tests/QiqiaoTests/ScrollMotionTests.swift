import AppKit
import ScreenCaptureKit
import Testing
@testable import Qiqiao

@MainActor private func page(height: Int = 3600) throws -> CGImage {
  let canvas = try #require(CGContext(data: nil, width: 720, height: height, bitsPerComponent: 8,
    bytesPerRow: 2880, space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  NSGraphicsContext.saveGraphicsState()
  defer { NSGraphicsContext.restoreGraphicsState() }
  NSGraphicsContext.current = NSGraphicsContext(cgContext: canvas, flipped: false)
  canvas.setFillColor(gray: 1, alpha: 1)
  canvas.fill(CGRect(x: 0, y: 0, width: 720, height: height))
  for i in 0..<(height / 30) {
    let text = "第 \(i) 行　双向滚动测试　编号 \(i * 173 + 241)  " + String(repeating: "示例", count: i % 9)
    (text as NSString).draw(at: CGPoint(x: 18, y: i * 30 + 4),
      withAttributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.black])
  }
  return try #require(canvas.makeImage())
}

@MainActor private func viewport(_ source: CGImage, _ y: Int) throws -> CGImage {
  let c = try #require(CGContext(data: nil, width: 720, height: 600, bitsPerComponent: 8,
    bytesPerRow: 2880, space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  c.draw(source, in: CGRect(x: 0, y: y + 600 - source.height, width: 720, height: source.height))
  c.setFillColor(gray: 0.55, alpha: 1)
  c.fill(CGRect(x: 708, y: 510 - y * 500 / (source.height - 600), width: 9, height: 80))
  if (4700...5500).contains(y) && source.height > 10000 {
    c.setFillColor(gray: y.isMultiple(of: 200) ? 0.2 : 0.6, alpha: 1)
    c.fill(CGRect(x: 570, y: 200, width: 96, height: 68))
  }
  return try #require(c.makeImage())
}

@MainActor @Test func scrollBurstWithMovingScrollbar() throws {
  let source = try page()
  var canvas = ScrollCanvas()
  for y in [1500, 1129, 703, 287, 0, 287, 718, 1134, 1500, 1917, 2333, 2714, 3000] {
    try canvas.append(viewport(source, y))
  }
  #expect(ScrollFrames.capacity(width: 2880, height: 1800) >= 4)
  try #require(canvas.height == 3600)
  let image = try canvas.rendered()
  let a = try #require(image.dataProvider?.data), b = try #require(source.dataProvider?.data)
  let left = try #require(CFDataGetBytePtr(a)), right = try #require(CFDataGetBytePtr(b))
  #expect((0..<3600).allSatisfy { memcmp(left + $0 * 2880, right + $0 * 2880, 708 * 4) == 0 })
}

// A real PNG hand-off, larger than the inline image limit. Use an isolated
// board and replace its content before acting on the copy notification.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["QQ_LONG_HANDOFF"] == "1"))
func longScreenshotToShelfDoesNotReadOrRewriteClipboard() async throws {
  _ = NSApplication.shared
  let source = try page(height: 30_600)
  let model = Model()
  let board = NSPasteboard.withUniqueName()
  let session = LongCapture(model: model, screen: try #require(NSScreen.main))
  model.scrolling = session
  model.busy = true
  defer { session.close(); model.shotResult.close(); board.releaseGlobally() }
  var destinations: [UUID] = []
  model.floatShelf = { destinations.append($0) }
  for y in Array(stride(from: 1500, through: 0, by: -250))
    + Array(stride(from: 250, through: 30_000, by: 250)) {
    _ = try await session.collect(viewport(source, y)) { true }
  }
  try #require(session.stitch.height == source.height)
  let task = try #require(session.finish(.copy(ShotClipboard(board))))
  await task.value
  let png = try #require(board.data(forType: .png))
  let rep = try #require(NSBitmapImageRep(data: png))
  #expect(rep.pixelsHigh == source.height && rep.pixelsWide == source.width)
  #expect(model.editing == nil && model.scrolling == nil && !model.busy)
  board.clearContents()
  try #require(board.setString("另一份内容", forType: .string))
  let revision = board.changeCount
  model.shotResult.shelveCopiedShot()
  model.shotResult.shelveCopiedShot()
  await model.contentTask?.value
  #expect(destinations == [model.deck.selected])
  try #require(model.shelf.urls.count == 1)
  let file = try #require(model.shelf.urls.first)
  #expect(try Data(contentsOf: file) == png)
  #expect(!model.deck.snapshotForStorage(includingContent: true).files.contains(file))
  #expect(board.changeCount == revision && board.string(forType: .string) == "另一份内容")
}

@MainActor @Test func screenshotOfferCannotFollowShelfSwitchOrReappearAfterDismissal() throws {
  _ = NSApplication.shared
  let model = Model()
  defer { model.shotResult.close() }
  let png = try Flatten.encodePNG(page(height: 60))
  model.shotResult.copied("已复制截图", png: png, model: model)
  let previous = model.deck.selected
  try model.deck.create()
  try model.deck.select(previous)
  model.shotResult.shelveCopiedShot()
  #expect(model.contentTask == nil)
  model.shotResult.copied("已复制截图", png: png, model: model)
  model.shotResult.close()
  model.shotResult.shelveCopiedShot()
  #expect(model.contentTask == nil && model.shelf.urls.isEmpty)
}

// A complete display sample may still contain tiles painted at different
// scroll positions. The following intact frame must advance exactly once.
@MainActor @Test func scrollRejectsAStalledTileWithoutLosingTheNextFrame() throws {
  let source = try page(height: 15600)
  func stalled(_ next: CGImage, _ old: CGImage, x: Int, width: Int) throws -> CGImage {
    let c = try #require(CGContext(data: nil, width: 720, height: 600, bitsPerComponent: 8,
      bytesPerRow: 2880, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let rect = CGRect(x: 0, y: 0, width: 720, height: 600)
    c.draw(next, in: rect)
    c.clip(to: CGRect(x: x, y: 0, width: width, height: 600))
    c.draw(old, in: rect)
    return try #require(c.makeImage())
  }
  for (start, step) in [(13000, 100), (1500, -100)] {
    let first = try viewport(source, start), current = try viewport(source, start + step)
    let next = try viewport(source, start + 2 * step)
    var canvas = ScrollCanvas()
    try canvas.append(first)
    try canvas.append(current)
    for (x, width) in [(216, 250), (128, 220), (0, 110), (368, 352)] {
      let partial = try stalled(next, current, x: x, width: width)
      #expect(throws: StitchError.ambiguous) { try canvas.append(partial) }
      try #require(canvas.height == 700 && canvas.count == 2)
    }
    try canvas.append(next)
    try #require(canvas.height == 800 && canvas.count == 3)
    let image = try canvas.rendered()
    let output = try #require(image.dataProvider?.data), input = try #require(source.dataProvider?.data)
    let a = try #require(CFDataGetBytePtr(output)), b = try #require(CFDataGetBytePtr(input))
    let y = min(start, start + 2 * step)
    #expect((0..<800).allSatisfy {
      memcmp(a + $0 * image.bytesPerRow, b + (y + $0) * source.bytesPerRow, 708 * 4) == 0
    })
    #expect(canvas.undo() && canvas.height == 700)
  }
  // A sidebar fixed from the first frame is not a stalled part of the document.
  var fixed = ScrollCanvas()
  let sidebar = try viewport(source, 0)
  for y in [400, 500, 600, 700] {
    try fixed.append(stalled(viewport(source, y), sidebar, x: 0, width: 110))
  }
  #expect(fixed.height == 900)
}

// Only the synthetic window is included in this optional live ScreenCaptureKit test.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["QQ_LIVE_SCROLL"] == "1"))
func scrollBurstLiveWindow() async throws {
  let scale = ProcessInfo.processInfo.environment["QQ_LIVE_SCALE"] == "2" ? 2 : 1
  _ = NSApplication.shared
  let height = 15600
  let source = try page(height: height)
  let primary = try #require(NSScreen.screens.first { ShotDisplay.read($0)?.id == CGMainDisplayID() })
  let frame = CGRect(x: primary.frame.midX - 360, y: primary.frame.midY - 300, width: 720, height: 600)
  let panel = NSPanel(contentRect: frame,
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  panel.isReleasedWhenClosed = false
  panel.hidesOnDeactivate = false
  panel.hasShadow = false
  panel.ignoresMouseEvents = true
  let view = try #require(panel.contentView)
  view.wantsLayer = true
  func display(_ y: Int) throws {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    view.layer?.contents = try viewport(source, y)
    CATransaction.commit()
    CATransaction.flush()
  }
  try display(1500)
  // The stream includes only this window. It must work with another
  // application in front, without covering the user's active document.
  panel.orderBack(nil)
  defer { panel.close() }
  try await Task.sleep(for: .milliseconds(200))
  let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
  let target = try #require(content.windows.first {
    $0.windowID == CGWindowID(panel.windowNumber) && $0.owningApplication?.processID == getpid()
  })
  let screen = try #require(content.displays.first { $0.displayID == CGMainDisplayID() })
  let identity = ScrollTarget(pid: getpid(), window: target.windowID, bounds: target.frame)
  let config = SCStreamConfiguration()
  // WindowServer can extend target.frame by a pixel on each side. As in
  // LongCapture, capture the selection itself without rescaling that border.
  config.sourceRect = CGRect(x: panel.frame.minX - primary.frame.minX, y: primary.frame.maxY - panel.frame.maxY,
    width: panel.frame.width, height: panel.frame.height)
  config.width = 720 * scale
  config.height = 600 * scale
  config.showsCursor = false
  config.pixelFormat = kCVPixelFormatType_32BGRA
  let (frames, stream) = try await ScrollFrames.capture(identity, display: screen,
    windows: content.windows, configuration: config)
  var stopped = false
  defer { if !stopped { frames.stop(stream) } }
  let run = Task { @MainActor in
    var canvas = ScrollCanvas()
    var missed = 0
    for try await sample in frames.samples {
      #expect(sample.source == identity && sample.checkedAtSource)
      do { canvas = try await canvas.adding(sample.image) }
      catch StitchError.ambiguous { missed += 1 }
    }
    return (canvas, missed)
  }
  defer { run.cancel() }
  try await Task.sleep(for: .milliseconds(300))
  for y in Array(stride(from: 1400, through: 0, by: -100)) + Array(stride(from: 100, through: height - 600, by: 100)) {
    try display(y)
    try await Task.sleep(for: .milliseconds(y == 0 ? 260 : 24))
  }
  try await Task.sleep(for: .milliseconds(400))
  frames.stop(stream)
  stopped = true
  let (canvas, missed) = try await run.value
  print("Live scroll height=\(canvas.height) position=\(canvas.position) segments=\(canvas.count) unmatched=\(missed)")
  #expect(canvas.height == height * scale && canvas.position == (height - 600) * scale)
}

@MainActor @Test func scrollPast10031WithRepaintAndRewind() throws {
  let source = try page(height: 15600)
  var canvas = ScrollCanvas()
  for y in stride(from: 0, to: 9431, by: 170) { try canvas.append(viewport(source, y)) }
  try canvas.append(viewport(source, 9431))
  try #require(canvas.height == 10031)
  // Animated status badge covers a small fraction of an otherwise matching page.
  func repaint(_ y: Int) throws -> CGImage {
    let c = try #require(CGContext(data: nil, width: 720, height: 600, bitsPerComponent: 8,
      bytesPerRow: 2880, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    c.draw(try viewport(source, y), in: CGRect(x: 0, y: 0, width: 720, height: 600))
    c.setFillColor(gray: 0.2, alpha: 1)
    c.fill(CGRect(x: 570, y: 200, width: 96, height: 68))
    if (4700...5500).contains(y) && source.height > 10000 {
    c.setFillColor(gray: y.isMultiple(of: 200) ? 0.2 : 0.6, alpha: 1)
    c.fill(CGRect(x: 570, y: 200, width: 96, height: 68))
  }
  return try #require(c.makeImage())
  }
  try canvas.append(repaint(9581))
  #expect(canvas.height == 10181)
  try canvas.append(viewport(source, 4323))
  #expect(canvas.position == 4323 && canvas.height == 10181)
  try canvas.append(viewport(source, 9801))
  #expect(canvas.position == 9801 && canvas.height == 10401)
  #expect(throws: StitchError.ambiguous) { try canvas.append(viewport(source, 13000)) }
  #expect(canvas.height == 10401)
}

// Two messages span different columns. Hovering or lazy drawing can change
// the card on one side without moving the text in the other column.
@MainActor @Test func scrollChatRepaintAndReverse() throws {
  let source = try page(height: 15600)
  func chat(_ y: Int, _ phase: Int) throws -> CGImage {
    let c = try #require(CGContext(data: nil, width: 720, height: 600, bitsPerComponent: 8,
      bytesPerRow: 2880, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    c.draw(source, in: CGRect(x: 0, y: y + 600 - source.height, width: 720, height: source.height))
    c.setFillColor(gray: phase.isMultiple(of: 2) ? 0.89 : 0.76, alpha: 1)
    c.fill(CGRect(x: 400, y: 180, width: 275, height: 155))
    c.setFillColor(gray: 0.95, alpha: 1)
    c.fill(CGRect(x: 0, y: 565, width: 720, height: 35))
    return try #require(c.makeImage())
  }
  var canvas = ScrollCanvas()
  let upward = Array(stride(from: 10828, through: 0, by: -246)) + [0]
  let offsets = upward + Array(stride(from: 240, through: 15000, by: 240)) + [15000]
  for (phase, y) in offsets.enumerated() {
    try canvas.append(chat(y, phase))
    try #require(canvas.position == (phase < upward.count ? 0 : y))
  }
  #expect(canvas.height == source.height)
  // Compare every row in the undisturbed text column, including all seams.
  let image = try canvas.rendered()
  let output = try #require(image.dataProvider?.data)
  let input = try #require(source.dataProvider?.data)
  let left = try #require(CFDataGetBytePtr(output)), right = try #require(CFDataGetBytePtr(input))
  #expect((35..<source.height).allSatisfy {
    memcmp(left + $0 * image.bytesPerRow, right + $0 * source.bytesPerRow, 390 * 4) == 0
  })
  var disconnected = ScrollCanvas()
  try disconnected.append(chat(0, 0))
  #expect(throws: StitchError.ambiguous) { try disconnected.append(chat(12631, 1)) }
}

// Chat history has large empty gutters, repeated short replies, variable bubble
// lengths and a moving scroll indicator. Exercise both directions and a last
// short movement that arrives while the user is already copying.
@MainActor @Test func chatCapturePreservesTheLastBubbleAndAllIntermediateRows() async throws {
  let height = 4_217
  let c = try #require(CGContext(data: nil, width: 720, height: height, bitsPerComponent: 8,
    bytesPerRow: 2880, space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  let source = try autoreleasepool {
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
    c.setFillColor(gray: 1, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: 720, height: height))
    var y = 14, i = 0
    while y < height - 84 {
      let x = i.isMultiple(of: 3) ? 380 : 48
      let rows = (i * 7 % 5) + 1
      NSColor(white: x == 48 ? 0.94 : 0.86, alpha: 1).setFill()
      let bubble = CGRect(x: x, y: y, width: 280, height: 18 + rows * 22)
      NSBezierPath(roundedRect: bubble, xRadius: 13, yRadius: 13).fill()
      for row in 0..<rows {
        let text = i == 0 ? "最后一条，明天见" : rows == 1 ? "好的" : "讨论记录 \(i) · 选项 \(row + 1)   #\(i * 67 + row)"
        (text as NSString).draw(at: CGPoint(x: x + 14, y: y + 10 + row * 22),
          withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.black])
      }
      y += 42 + rows * 22
      i += 1
    }
    return try #require(c.makeImage())
  }
  let model = Model()
  let session = LongCapture(model: model, screen: try #require(NSScreen.main))
  let board = NSPasteboard.withUniqueName()
  model.scrolling = session
  defer { session.close(); board.releaseGlobally() }
  for offset in [618, 413, 207, 83, 0] + Array(stride(from: 187, through: 3540, by: 187)) {
    _ = try await session.collect(viewport(source, offset)) { true }
    try #require(!session.reconnecting)
  }
  let feed = ScrollFrames(width: 720, height: 600)
  session.listen(to: feed, allowed: { true }, onStop: {})
  feed.receive(try viewport(source, 3552))
  let action = try #require(session.finish(.copy(ShotClipboard(board))) { _ in })
  feed.receive(try viewport(source, height - 600))
  await action.value
  let png = try #require(board.data(forType: .png))
  let image = try #require(NSBitmapImageRep(data: png)?.cgImage)
  try #require(image.width == 720 && image.height == height)
  c.setBlendMode(.copy)
  c.draw(image, in: CGRect(x: 0, y: 0, width: 720, height: height))
  let left = try #require(c.data)
  let bytes = try #require(source.dataProvider?.data)
  let right = try #require(CFDataGetBytePtr(bytes))
  #expect((0..<height).allSatisfy { memcmp(left + $0 * 2880, right + $0 * 2880, 708 * 4) == 0 })
}
