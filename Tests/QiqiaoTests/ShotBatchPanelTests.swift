import SwiftUI
import Testing

@testable import Qiqiao

@Test @MainActor func shotBatchDeliverySelectionKeepsCommonButtonsStationary() throws {
  _ = NSApplication.shared
  let inputs = (1...2).map { ShelfImageInput(URL(fileURLWithPath: "/synthetic/\($0).png")) }
  let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 642, height: 36),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  panel.isReleasedWhenClosed = false
  panel.appearance = NSAppearance(named: .aqua)
  defer { panel.close() }

  // Read the button backgrounds above the text, relative to one another.
  // No reference font, symbol widths or pre-recorded screenshot required.
  func spans(_ count: Int) throws -> [Range<Int>] {
    let bar = ShotBatchDeliveryBar(files: Array(inputs.prefix(count)), accesses: [:],
      onBusy: { _ in }, report: { _ in })
    let host = NSHostingView(rootView: bar.background(Color.white))
    host.sizingOptions = []
    panel.contentView = host
    host.layoutSubtreeIfNeeded()
    let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: image)
    var runs = [Range<Int>]()
    var start: Int?
    for x in 0..<image.pixelsWide {
      let c = try #require(image.colorAt(x: x, y: image.pixelsHigh / 4)?.usingColorSpace(.sRGB))
      if min(c.redComponent, c.greenComponent, c.blueComponent) < 0.98 {
        if start == nil { start = x }
      } else if let first = start {
        runs.append(first..<x)
        start = nil
      }
    }
    if let start { runs.append(start..<image.pixelsWide) }
    return runs
  }
  let one = try spans(1), two = try spans(2)
  try #require(one.count == 4 && two.count == 5, "single \(one), multiple \(two)")
  #expect(one.prefix(3) == two.prefix(3))
  #expect(one.last == two.last)
}

@Test func shotBatchPanelPreviewAndDeliveryUseDifferentSelections() {
  let inputs = (1...4).map { ShelfImageInput(URL(fileURLWithPath: "/synthetic/\($0).png")) }
  let order = inputs.map(\.url)
  var selection = ShotBatchPanelSelection()
  selection.reconcile(from: [], to: order)
  #expect(selection.preview == order[0])
  selection.show(order[2])
  #expect(selection.targets(inputs).map(\.url) == order)

  // Click order and preview changes cannot override the sequence the user arranged.
  selection.selectAll(false, in: order)
  selection.toggle(order[3], in: order)
  selection.toggle(order[1], in: order)
  selection.show(order[0])
  #expect(selection.targets(inputs).map(\.url) == [order[1], order[3]])
  let reversed = Array(inputs.reversed())
  selection.reconcile(from: order, to: reversed.map(\.url))
  #expect(selection.preview == order[0])
  #expect(selection.targets(reversed).map(\.url) == [order[3], order[1]])
}

@Test func shotBatchPanelRemoveUndoAndNewCapturesPreserveExplicitChoice() {
  let images = (1...4).map { ShelfImageInput(URL(fileURLWithPath: "/synthetic/\($0).png")) }
  let three = Array(images.prefix(3))
  let urls = three.map(\.url)
  var selection = ShotBatchPanelSelection()
  selection.reconcile(from: [], to: urls)
  #expect(selection.targets(images).count == 4)
  selection.selectAll(false, in: urls)
  selection.toggle(urls[1], in: urls)
  let remaining = [three[0], three[2]]
  selection.reconcile(from: urls, to: remaining.map(\.url))
  #expect(selection.preview == urls[2])
  #expect(selection.targets(remaining).isEmpty)
  selection.reconcile(from: remaining.map(\.url), to: urls)
  #expect(selection.targets(three).map(\.url) == [urls[1]])

  selection.toggle(urls[0], in: urls)
  selection.toggle(urls[2], in: urls)
  #expect(selection.targets(images).map(\.url) == urls)
  selection.selectAll(true, in: urls)
  #expect(selection.targets(images).map(\.url) == urls)
  selection.selectAll(false, in: urls)
  selection.reconcile(from: urls, to: [])
  #expect(selection.preview == nil)
  selection.reconcile(from: [], to: images.map(\.url))
  #expect(selection.preview == urls[0])
  #expect(selection.targets(images).isEmpty)
}

@Test func shotBatchPanelReorderCancelsOutsideTheList() {
  let height = ShotBatchPanelSelection.rowHeight
  let width = ShotBatchPanelSelection.listWidth
  func target(_ x: CGFloat, _ y: CGFloat) -> Int? {
    ShotBatchPanelSelection.destination(CGPoint(x: x, y: y), count: 4)
  }
  #expect(target(0, 0) == 0)
  #expect(target(width - 1, height) == 1)
  #expect(target(25, 4 * height - 1) == 3)
  #expect(target(-1, 20) == nil)
  #expect(target(width, 20) == nil)
  #expect(target(25, -1) == nil)
  #expect(target(25, 4 * height) == nil)
  #expect(target(25, .nan) == nil)
}

@Test @MainActor func shotBatchPanelRejectedDragDoesNotEmitFileOrClick() throws {
  _ = NSApplication.shared
  let handle = ShelfDrag.Handle(frame: NSRect(x: 0, y: 0, width: 60, height: 60))
  handle.urls = [URL(fileURLWithPath: "/synthetic/unreadable.png")]
  var validations = 0
  var clicks = 0
  handle.onClick = { clicks += 1 }
  handle.validateDrag = { validations += 1; return false }
  handle.onDrag = { _, _ in Issue.record("校验未通过的批次不应交给拖放会话") }
  func mouse(_ type: NSEvent.EventType, x: CGFloat = 20) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 20),
      modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
      eventNumber: 1, clickCount: 1, pressure: 1))
  }
  handle.mouseDown(with: try mouse(.leftMouseDown))
  handle.mouseDragged(with: try mouse(.leftMouseDragged, x: 22))
  #expect(validations == 0)
  handle.mouseDragged(with: try mouse(.leftMouseDragged, x: 30))
  handle.mouseDragged(with: try mouse(.leftMouseDragged, x: 40))
  handle.mouseUp(with: try mouse(.leftMouseUp))
  #expect(validations == 1 && clicks == 0)
  handle.mouseDown(with: try mouse(.leftMouseDown))
  handle.mouseUp(with: try mouse(.leftMouseUp))
  #expect(validations == 1 && clicks == 1)
}

@Test @MainActor func shotBatchPanelDelayedReceiverRetainsOnlyAcceptedPromisedFiles() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let pool = ShelfPromiseDirectory.Pool(in: root)
  let bytes = Data("延迟打开文件的接收方".utf8)
  func drop(_ operation: NSDragOperation) throws -> (sent: URL, other: URL, text: URL) {
    let directory = try ShelfPromiseDirectory(pool: pool)
    let sent = directory.url.appendingPathComponent("sent.txt")
    let other = directory.url.appendingPathComponent("other.txt")
    for url in [sent, other] { try bytes.write(to: url) }
    let text = try ShelfAccess.materialize(.text("普通内容"))
    let handle = ShelfDrag.Handle()
    handle.promisedReadGrace = .milliseconds(400)
    handle.urls = [sent, text.url]
    handle.accesses = [
      sent: try ShelfAccess.promised(sent, in: directory),
      other: try ShelfAccess.promised(other, in: directory),
      text.url: text.access,
    ]
    handle.begin(3)
    // Simulate a SwiftUI rebind, then the user closing the original batch.
    handle.urls = []
    handle.accesses = [:]
    handle.end(3, operation: operation)
    return (sent, other, text.url)
  }
  for op: NSDragOperation in [[], .delete, .move, .generic] {
    let rejected = try drop(op)
    #expect(!FileManager.default.fileExists(atPath: rejected.sent.path))
  }
  let accepted = try drop(.copy)
  #expect(!FileManager.default.fileExists(atPath: accepted.other.path))
  #expect(!FileManager.default.fileExists(atPath: accepted.text.path))
  let received = try await Task.detached {
    try await Task.sleep(for: .milliseconds(20))
    return try Data(contentsOf: accepted.sent)
  }.value
  #expect(received == bytes)
  let deadline = ContinuousClock.now + .seconds(2)
  while FileManager.default.fileExists(atPath: accepted.sent.path) && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  #expect(!FileManager.default.fileExists(atPath: accepted.sent.path))
}

private func shotPanelPNG() throws -> Data {
  let context = try #require(CGContext(
    data: nil, width: 800, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.clear(CGRect(x: 0, y: 0, width: 800, height: 400))
  context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
  context.fill(CGRect(x: 400, y: 0, width: 400, height: 400))
  return try Flatten.encodePNG(#require(context.makeImage()))
}

@Test func shotBatchPanelPreviewReadsFlattenedPixelsAndRejectsReplacement() async throws {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
  let png = try shotPanelPNG()
  try png.write(to: file, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: file) }
  let input = ShelfImageInput(file)
  let reader = ShotBatchPreviewReader.shared
  let thumbnail = try await reader.read(input, mode: .thumbnail)
  #expect(thumbnail.original == CGSize(width: 800, height: 400))
  #expect(thumbnail.image.width == 240 && thumbnail.image.height == 120)
  let bitmap = NSBitmapImageRep(cgImage: thumbnail.image)
  #expect(bitmap.colorAt(x: 20, y: 50)?.alphaComponent == 0)
  let color = try #require(bitmap.colorAt(x: 180, y: 50)?.usingColorSpace(.sRGB))
  #expect(color.redComponent > 0.95 && color.alphaComponent == 1)
  let detail = try await reader.read(input, mode: .detail)
  #expect(detail.image.width == 800 && detail.image.height == 400)
  // The same bytes at a different inode are a different selection.
  try png.write(to: file, options: .atomic)
  await #expect(throws: ShelfImages.Failure.sourceChanged) {
    _ = try await reader.read(input, mode: .thumbnail)
  }
}

@Test(arguments: [true, false])
func shotBatchPanelLongImageOpensReadableWithWholeImageAvailable(vertical: Bool) async throws {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
  let width = vertical ? 124 : 6400
  let height = vertical ? 4800 : 100
  let context = try #require(CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.clear(CGRect(x: 0, y: 0, width: width, height: height))
  try Flatten.encodePNG(#require(context.makeImage())).write(to: file, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: file) }
  let input = ShelfImageInput(file)
  let reader = ShotBatchPreviewReader.shared
  let preview = try await reader.read(input, mode: .automatic)
  #expect(preview.long && preview.detail && preview.vertical == vertical)
  #expect(preview.image.width == width && preview.image.height == height)
  let tile = try await reader.read(input, mode: .thumbnail)
  #expect(tile.image.width == tile.image.height && tile.image.width >= 40)
  let fit = try await reader.read(input, mode: .fit)
  #expect(!fit.detail && fit.original == preview.original)
  #expect(max(fit.image.width, fit.image.height) <= 2048)
}

@Test @MainActor func shotBatchPanelHostedDragUsesVisibleOrderAndSurvivesRejection() async throws {
  _ = NSApplication.shared
  let suite = "qiqiao.test.shot-panel.\(UUID())"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let model = Model(clipDefaults: defaults, menuDefaults: defaults)
  let batch = ShotBatch(model)
  model.shotBatch = batch
  defer { batch.shutdown(discard: true) }
  let png = try shotPanelPNG()
  for _ in 0..<4 { try await batch.receive(png, ticket: batch.begin()) }
  batch.review()
  let order = batch.files.map(\.url)
  try #require(order.count == 4)

  // Never make the panel key or touch NSPasteboard.general. Exercise the
  // actual NSViewRepresentable handles, including the one on the bottom bar.
  let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 670, height: 430),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  panel.isReleasedWhenClosed = false
  defer { panel.contentView = nil; panel.close() }
  let host = NSHostingView(rootView: ShotBatchPanel(batch: batch))
  host.sizingOptions = []
  panel.contentView = host
  func handle(_ targets: [URL]) async throws -> ShelfDrag.Handle {
    func find(in view: NSView) -> ShelfDrag.Handle? {
      if let drag = view as? ShelfDrag.Handle, drag.urls == targets { return drag }
      for child in view.subviews {
        if let drag = find(in: child) { return drag }
      }
      return nil
    }
    let deadline = ContinuousClock.now + .seconds(2)
    while ContinuousClock.now < deadline {
      host.layoutSubtreeIfNeeded()
      if let drag = find(in: host), !drag.bounds.isEmpty { return drag }
      try await Task.sleep(for: .milliseconds(20))
    }
    return try #require(find(in: host))
  }
  let all = try await handle(order)
  #expect(!all.bounds.isEmpty && host.bounds.contains(all.convert(all.bounds, to: host)))
  let second = try await handle([order[1]])
  second.onClick?()
  #expect(batch.panelSelection.preview == order[1])
  #expect(batch.panelSelection.targets(batch.files).map(\.url) == order)

  batch.panelSelection.selectAll(false, in: order)
  batch.panelSelection.toggle(order[1], in: order)
  batch.panelSelection.toggle(order[3], in: order)
  batch.reverse()
  let subset = try await handle([order[3], order[1]])
  #expect(subset.validateDrag?() == true)
  subset.begin(7)
  #expect(batch.delivering)
  batch.reverse()
  #expect(batch.files.map(\.url) == Array(order.reversed()))
  subset.end(7, operation: [])
  #expect(!batch.delivering && !batch.message.isEmpty)
  #expect(subset.validateDrag?() == true)
  #expect(batch.panelSelection.targets(batch.files).map(\.url) == [order[3], order[1]])
}
