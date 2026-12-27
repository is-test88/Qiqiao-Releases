import AppKit
import CoreText
import Foundation
import Testing

@testable import Qiqiao

@Test func nativeCaptureGeometry() throws {
  let size = CGSize(width: 1440, height: 900)
  let reverse = try ShotGeometry(
    selection: CGRect(x: 250, y: 320, width: -150, height: -20), display: size, scale: 2)
  #expect(reverse.source == CGRect(x: 100, y: 580, width: 150, height: 20))
  #expect(reverse.width == 300 && reverse.height == 40)
  let corner = try ShotGeometry(
    selection: CGRect(x: 1439, y: 899, width: 1, height: 1), display: size, scale: 1)
  #expect(corner.source.origin == CGPoint(x: 1439, y: 0))
  for invalid in [
    CGRect.zero, CGRect(x: -1, y: 0, width: 10, height: 10),
    CGRect(x: 0, y: 890, width: 10, height: 11),
  ] {
    #expect(throws: ShotError.invalid) {
      try ShotGeometry(selection: invalid, display: size, scale: 1)
    }
  }
  #expect(throws: ShotError.size) {
    try ShotGeometry(selection: CGRect(origin: .zero, size: size), display: size, scale: 10)
  }
}

private func ocrSample(_ text: String) throws -> CGImage {
  let context = try #require(
    CGContext(
      data: nil, width: 900, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  )
  context.setFillColor(gray: 1, alpha: 1)
  context.fill(CGRect(x: 0, y: 0, width: 900, height: 180))
  context.textPosition = CGPoint(x: 40, y: 60)
  let line = CTLineCreateWithAttributedString(
    NSAttributedString(
      string: text,
      attributes: [
        .font: CTFontCreateWithName("Helvetica" as CFString, 68, nil),
        .foregroundColor: CGColor(gray: 0, alpha: 1),
      ]))
  CTLineDraw(line, context)
  return try #require(context.makeImage())
}
@MainActor @Test func ocrKeepsOriginalOnCancellation() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.setString("原值", forType: .string)
  let start = board.changeCount
  let image = try ocrSample("Hello World")
  let task = Task { try await Capture.copyText(image, board: board) }
  task.cancel()
  await #expect(throws: CancellationError.self) { try await task.value }
  #expect(board.changeCount == start)
  let blank = try ocrSample("")
  _ = try await Capture.copyText(blank, board: board)
  #expect(board.changeCount == start)
  _ = try await Capture.copyText(image, board: board)
  #expect(board.string(forType: .string)?.contains("Hello") == true)
}

@MainActor @Test func screenReadingKeepsNewClipboard() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let session = ReadingSession()
  var received: [Capture.ReadingResult] = []
  let image = try ocrSample("Hello World")
  let beforeSelection = board.changeCount
  board.clearContents()
  board.setString("changed during selection", forType: .string)
  session.scan(image, qr: false, board: board, original: beforeSelection) { received.append($0) }
  await session.task?.value
  #expect(board.string(forType: .string) == "changed during selection")
  session.scan(image, qr: false, board: board) { received.append($0) }
  board.clearContents()
  board.setString("new", forType: .string)
  let count = board.changeCount
  await session.task?.value
  #expect(!session.active && board.changeCount == count)
  #expect(received.count == 2)
  for outcome in received {
    guard case .pending(let text, let message) = outcome else {
      Issue.record("剪贴板已变更，识别结果应等待用户确认")
      continue
    }
    #expect(message.contains("未覆盖") && text.contains("Hello"))
  }
  session.scan(image, qr: false, board: board) { _ in Issue.record("late result") }
  let old = session.task
  session.close()
  await old?.value
  #expect(board.changeCount == count)
}

@MainActor @Test func shelfReadingBatchPrivacy() async throws {
  let session = ReadingSession()
  let files = ["first", "bad", "blank", "last"].map { URL(fileURLWithPath: "/tmp/" + $0) }
  session.begin(files, shelf: Shelf()) { input in
    switch input.url.lastPathComponent {
    case "bad": throw CocoaError(.fileReadCorruptFile)
    case "blank": return ImageReading()
    case "first": return ImageReading(text: "第一行", codes: ["https://example.invalid"])
    default: return ImageReading(text: "last line")
    }
  }
  await session.task?.value
  #expect(session.rows.map(\.name) == ["first", "bad", "blank", "last"])
  #expect(session.rows[1].value.issue != nil && session.rows[2].value.empty)
  let batch = session.textBatch
  #expect(batch.items == ["第一行", "last line"])
  #expect(batch.combined == "第一行\n\nlast line")
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  #expect(ReadingSession.write(batch.combined, to: board) == board.changeCount)
  #expect(board.string(forType: .string) == batch.combined)
  #expect(board.data(forType: .URL) == nil)
  let version = board.changeCount
  #expect(ReadingSession.write("", to: board) == nil)
  #expect(board.changeCount == version)
  session.close()
  #expect(session.textBatch.combined.isEmpty && !session.active)
}

@MainActor @Test func readingSessionRejectsLateResults() async {
  let session = ReadingSession()
  let url = URL(fileURLWithPath: "/tmp/example")
  session.begin([url], shelf: Shelf()) { _ in
    try? await Task.sleep(for: .seconds(1))
    return ImageReading(text: "stale")
  }
  let old = session.task
  await Task.yield()
  session.begin([url], shelf: Shelf()) { _ in ImageReading(text: "fresh") }
  await session.task?.value
  await old?.value
  #expect(session.textBatch.combined == "fresh")
}

@Test func recognitionWorkerTimeout() async throws {
  await #expect(throws: ReadingWorker.Failure.timedOut) {
    try await ReadingWorker.run(timeout: .milliseconds(10)) {
      Thread.sleep(forTimeInterval: 0.1)
      return "late"
    }
  }
  let fresh = try await ReadingWorker.run { "fresh" }
  #expect(fresh == "fresh")
}

@MainActor @Test func editorReadsCommittedPixelsOnly() async throws {
  let sample = try ocrSample("Hello          World")
  let session = EditorReading()
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.setString("old", forType: .string)
  let version = board.changeCount
  var h = MarkHistory()
  h.change { $0.append(Mark(ink: .redact, points: [.zero, CGPoint(x: 0.3, y: 1)])) }
  session.begin(sample, marks: h.marks)
  await session.task?.value
  #expect(session.text == "World")
  #expect(board.changeCount == version)
  session.copy(to: board)
  #expect(board.string(forType: .string) == "World")
  session.clear()
  #expect(session.text.isEmpty && !session.active)
  h.undo()
  session.begin(sample, marks: h.marks)
  await session.task?.value
  #expect(session.text.contains("Hello") && session.text.contains("World"))
  session.begin(sample, marks: h.marks)
  let old = session.task
  await Task.yield()
  h.redo()
  h.change {
    $0.append(Mark(ink: .redact, points: [.zero, CGPoint(x: 1, y: 1)]))
    $0.append(Mark(ink: .label, points: [CGPoint(x: 0.1, y: 0.4)], caption: "Hidden"))
  }
  session.begin(sample, marks: h.marks)
  await old?.value
  await session.task?.value
  #expect(session.active && session.text.isEmpty && session.notice == "没有识别到文字")
  session.copy(to: board)
  #expect(board.string(forType: .string) == "World")
}

@MainActor @Test func screenReadingEndsOnNavigationButNotFocusLoss() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model()
  model.select(.capture)
  let host = Qiqiao.Host(model: model)
  let image = try ocrSample("Hello World")
  for search in [true, false] {
    model.select(.capture)
    let original = board.changeCount
    model.reading.scan(image, qr: false, board: board) { _ in Issue.record("late OCR result") }
    let task = try #require(model.reading.task)
    host.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: host.panel))
    #expect(!task.isCancelled && model.reading.copying)
    if search { model.query = "暂存" } else { model.settings = true }
    #expect(task.isCancelled && model.acceptsShelfFiles && !model.reading.active)
    await task.value
    #expect(board.changeCount == original && model.note == "已取消识别")
  }
}

@Test func shelfReadingIssuesDoNotExposeBackingFilenames() {
  let name = "图像 · 资料\n内部副本「B」.png"
  let failures: [ShelfImages.Failure] = [.input(name), .multiple(name), .limit(name), .encoding(name)]
  for failure in failures {
    // Standalone exports must identify their input. A named reading row must not
    // expose an underlying scratch filename, even when it contains punctuation.
    #expect(failure.message.contains(name))
    #expect(!failure.rowMessage.isEmpty)
    #expect(!failure.rowMessage.contains("内部副本"))
    #expect(!failure.rowMessage.contains("资料"))
  }
  #expect(Set(failures.map(\.rowMessage)).count == failures.count)
  #expect(ShelfImages.Failure.sourceChanged.rowMessage == ShelfImages.Failure.sourceChanged.message)
}

@MainActor @Test func shelfReadingTargetsAndStaleRequests() async throws {
  let model = Model()
  let origin = model.deck.selected
  let a = try ShelfAccess.materialize(.text("第一行"))
  let b = try ShelfAccess.materialize(.text("第二行"))
  let c = try ShelfAccess.materialize(.text("第三行"))
  model.shelf = Shelf(urls: [a.url, b.url, c.url],
    accesses: [a.url: a.access, b.url: b.access, c.url: c.access])
  let selection: Set<URL> = [c.url, a.url]
  func request(_ url: URL?) -> ShelfMenuRequest {
    ShelfMenuRequest(model: model, origin: origin, selection: selection, clicked: url)
  }
  #expect(request(nil).files == [a.url, c.url])
  #expect(request(b.url).files == [b.url])
  let both = request(c.url)
  both.startReading(in: model, pending: true)
  #expect(!model.reading.active)
  both.startReading(in: model, pending: false)
  #expect(model.reading.total == 2)
  await model.reading.task?.value
  #expect(model.reading.rows.map(\.name) == ["第一行", "第三行"])
  #expect(model.reading.rows.allSatisfy { $0.value.issue == "无法读取静态图片" })
  model.reading.close()
  try model.deck.create()
  try model.deck.select(origin)
  both.startReading(in: model, pending: false)
  #expect(!model.reading.active)
  let stale = request(nil)
  model.shelf.missing.insert(c.url)
  stale.startReading(in: model, pending: false)
  #expect(!model.reading.active && request(c.url).files.isEmpty)
  #expect(model.shelf.urls == [a.url, b.url, c.url])
}

@Test func nativeCaptureFrozenCropUsesTopLeftPixelsAndReleasesSource() async throws {
  let bounds = CGRect(x: -8, y: -30, width: 8, height: 6)
  let display = ShotDisplay(id: 7, frame: bounds, quartz: bounds, scale: 2)
  let context = try #require(CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8,
    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.setFillColor(gray: 0, alpha: 1)
  context.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
  context.setFillColor(gray: 1, alpha: 1)
  context.fill(CGRect(x: 3, y: 9, width: 5, height: 3))
  let image = try #require(context.makeImage())
  let still = SelectionStill(image: image, canvas: bounds, scale: 2, window: false)
  context.clear(CGRect(x: 0, y: 0, width: 16, height: 12))
  let area = try ShotArea(CGRect(x: 1.5, y: 4.5, width: 2.5, height: 1.5), on: display)
  let crop = try await still.output(area, marked: false)
  #expect(crop.width == 5 && crop.height == 3)
  #expect(crop.dataProvider !== image.dataProvider)
  let data = try #require(crop.dataProvider?.data)
  let bytes = try #require(CFDataGetBytePtr(data))
  for y in 0..<3 {
    for x in 0..<5 { #expect(bytes[y * crop.bytesPerRow + 4 * x] == 255) }
  }
}

@MainActor @Test func nativeCaptureMovingRegionKeepsFrameAndClearingCancelsIt() async throws {
  let view = RegionView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
  view.minimum = 1
  var calls = 0
  let image = try ocrSample("still")
  view.freeze = { _ in
    calls += 1
    return SelectionStill(image: image, canvas: .zero, scale: 1, window: false)
  }
  view.rect = CGRect(x: 5, y: 5, width: 70, height: 70)
  let task = try #require(view.stillTask)
  _ = try await task.value
  view.rect.origin.x += 10
  #expect(view.stillTask == task)
  #expect(calls == 1)
  view.rect = .zero
  #expect(view.stillTask == nil)
  view.rect = CGRect(x: 2, y: 4, width: 60, height: 60)
  _ = try await view.stillTask?.value
  #expect(calls == 2)
  view.discardStill()
}

@MainActor @Test func screenReadingRetriesBlankAreasWithoutChangingTheClipboard() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let session = ReadingSession()
  let blank = try ocrSample("")
  let stamp = try #require(Clip.writePlain("已有内容", to: board))
  var results: [Capture.ReadingResult] = []
  for qr in [false, true] {
    session.scan(blank, qr: qr, board: board) { results.append($0) }
    await session.task?.value
    #expect(!session.active && session.rows.isEmpty && board.changeCount == stamp)
  }
  #expect(results.count == 2)
  for (index, outcome) in results.enumerated() {
    guard case .retry(let reason) = outcome else {
      Issue.record("空白选区不应产生复制结果")
      continue
    }
    #expect(reason.contains(index == 0 ? "文字" : "二维码"))
  }
  let image = try ocrSample("Hello World")
  session.scan(image, qr: false, board: board) { results.append($0) }
  await session.task?.value
  #expect(results.last == .copied)
  #expect(board.string(forType: .string)?.contains("Hello") == true)
}
