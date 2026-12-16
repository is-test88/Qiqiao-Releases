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

// Only the synthetic window is included in this optional live ScreenCaptureKit test.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["QQ_LIVE_SCROLL"] == "1"))
func scrollBurstLiveWindow() async throws {
  let scale = ProcessInfo.processInfo.environment["QQ_LIVE_SCALE"] == "2" ? 2 : 1
  _ = NSApplication.shared
  let height = 15600
  let source = try page(height: height)
  let panel = NSPanel(contentRect: CGRect(x: 50, y: 60, width: 720, height: 600),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  panel.isReleasedWhenClosed = false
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
  panel.orderFrontRegardless()
  defer { panel.close() }
  try await Task.sleep(for: .milliseconds(200))
  let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
  let target = try #require(content.windows.first { $0.windowID == CGWindowID(panel.windowNumber) })
  let config = SCStreamConfiguration()
  config.width = 720 * scale
  config.height = 600 * scale
  config.showsCursor = false
  config.pixelFormat = kCVPixelFormatType_32BGRA
  let frames = ScrollFrames(width: config.width, height: config.height)
  let stream = try await frames.start(filter: SCContentFilter(desktopIndependentWindow: target), configuration: config)
  var stopped = false
  defer { if !stopped { frames.stop(stream) } }
  let run = Task { @MainActor in
    var canvas = ScrollCanvas()
    var missed = 0
    for try await image in frames.images {
      do { canvas = try await canvas.adding(image) }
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
