import AppKit
import ImageIO
import Testing

@testable import Qiqiao

// No screen recording, global shortcuts, general pasteboard or user files.
private enum CollectionFixture {
  static let size = CGSize(width: 400, height: 240)
  static func canvas(_ size: CGSize) throws -> CGContext {
    try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height),
      bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  }

  static func frame(_ n: Int, secret: Bool = false) throws -> CGImage {
    let c = try canvas(size)
    c.clear(CGRect(origin: .zero, size: size))
    let color = try #require(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     components: [CGFloat(n) / 5, 0.5, 0.8, 1]))
    c.setFillColor(color)
    c.fill(CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 8))
    if n == 2 {
      if secret { c.clear(CGRect(x: 110, y: 75, width: 180, height: 90)) }
      c.setFillColor(gray: secret ? 1 : 0, alpha: secret ? 0.5 : 1)
      c.fill(CGRect(x: 125, y: 95, width: 150, height: 50))
    }
    return try #require(c.makeImage())
  }

  static func annotations(_ n: Int) -> [Mark] {
    if n == 2 {
      return [Mark(ink: .mosaic, points: [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.75)])]
    }
    if n == 3 {
      return [Mark(ink: .arrow, points: [CGPoint(x: 0.2, y: 0.5), CGPoint(x: 0.8, y: 0.5)], weight: 4)]
    }
    return []
  }

  static func sealed(_ n: Int, secret: Bool = false) async throws -> Data {
    try await Flatten.png(frame(n, secret: secret), marks: annotations(n))
  }

  static func check(_ image: CGImage, id: Int, strip: Int = 0, compressed: Bool = false) throws {
    let scale: CGFloat = compressed ? 0.5 : 1
    let h = Int(size.height * scale)
    #expect(image.width == Int(size.width * scale))
    // Compare actual sRGB bytes, avoiding the current display's AppKit profile.
    let decoded = try canvas(CGSize(width: image.width, height: image.height))
    decoded.setBlendMode(.copy)
    decoded.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let buffer = try #require(decoded.data?.assumingMemoryBound(to: UInt8.self))
    func pixel(_ x: Int, _ y: Int) throws -> NSColor {
      let row = y + h * strip
      try #require((0..<image.height).contains(row) && (0..<image.width).contains(x))
      let p = buffer + row * decoded.bytesPerRow + x * 4
      return NSColor(srgbRed: CGFloat(p[0]) / 255, green: CGFloat(p[1]) / 255,
                     blue: CGFloat(p[2]) / 255, alpha: CGFloat(p[3]) / 255)
    }
    defer { withExtendedLifetime(decoded) {} }
    let marker = try pixel(20, 20)
    #expect(abs(marker.redComponent - CGFloat(id) / 5) < (compressed ? 0.06 : 0.025))
    let clear = try pixel(1, 1)
    #expect(clear.alphaComponent == (compressed ? 1 : 0))
    if id == 2 || id == 3 {
      let middle = try pixel(image.width / 2, h / 2)
      #expect(middle.alphaComponent == 1)
      if id == 3 {
        #expect(middle.redComponent > 0.85)
        #expect(middle.greenComponent < 0.4)
      }
    }
  }
}

@MainActor @Test func shotBatchFourImagesEndToEnd() async throws {
  _ = NSApplication.shared
  let model = Model()
  let batch = ShotBatch(model)
  model.shotBatch = batch
  let board = NSPasteboard.withUniqueName()
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer {
    batch.shutdown(discard: true)
    board.releaseGlobally()
    try? FileManager.default.removeItem(at: root)
  }
  let original = root.appendingPathComponent("已有资料.txt")
  try Data([1, 2, 3]).write(to: original)
  model.shelf.urls = [original]
  let selected = model.deck.selected
  let guardText = "existing content"
  #expect(board.setString(guardText, forType: .string))
  let version = board.changeCount
  for id in 1...4 {
    if id == 3 {
      let abandoned = try batch.begin()
      batch.cancelSelection(abandoned)
      #expect(batch.count == 2 && batch.phase == .ready)
      await #expect(throws: CancellationError.self) {
        try await batch.receive(Data(), ticket: abandoned)
      }
    }
    let ticket = try batch.begin()
    let data = try await CollectionFixture.sealed(id)
    if id == 2 {
      let variant = try await CollectionFixture.sealed(id, secret: true)
      #expect(data == variant)
    }
    try await batch.receive(data, ticket: ticket)
    #expect(batch.count == id && batch.phase == .ready)
    #expect(model.shelf.urls == [original] && model.deck.selected == selected)
    #expect(model.deck.pages.count == 2)
    #expect(board.changeCount == version)
  }
  let archived = model.deck.snapshotForStorage(includingContent: true)
  #expect(archived.files == [original] && archived.layout?.items.count == 1)
  let first = batch.files.map(\.url)
  batch.review()
  batch.reverse()
  batch.move(first[2], to: 0)
  let expected = [3, 4, 2, 1]
  let order = expected.map { first[$0 - 1] }
  #expect(batch.files.map(\.url) == order)
  batch.remove(first[0])
  #expect(batch.count == 3)
  batch.undo()
  batch.redo()
  batch.undo()
  #expect(batch.files.map(\.url) == order)
  #expect(model.deck.pages.last?.shelf.urls == order)
  let handle = ShelfDrag.Handle()
  handle.urls = order
  handle.onDrag = { began, operation in
    if began { batch.delivering = true } else { batch.finishDrag(operation) }
  }
  handle.begin(1)
  batch.remove(first[1])
  batch.dismiss()
  #expect(batch.delivering && batch.phase == .reviewing)
  handle.end(1, operation: [])
  #expect(batch.message.contains("未确认接收") && !batch.delivering)
  #expect(batch.files.map(\.url) == order)
  handle.begin(2)
  handle.end(2, operation: .copy)
  #expect(batch.message.contains("保留") && handle.urls == order)
  let delivery = ShotBatchDelivery(files: batch.files, accesses: batch.accesses)
  let result = try await delivery.export(.originals, to: root)
  let long = try await delivery.export(.longImage, to: root)
  let pdf = try await delivery.export(.pdf, to: root)
  let compression = ShelfImages(format: .jpeg, edge: 200, quality: 85)
  let preview = try await delivery.preview(compression)
  let compressed = try await delivery.export(.compressed(compression), to: root)
  let byteCount = try compressed.files.reduce(0) { try $0 + Data(contentsOf: $1).count }
  #expect(preview.outputBytes == Int64(byteCount))
  let combined = try ShelfImages().pixels(long.url)
  #expect(combined.width == 400 && combined.height == 960)
  let document = try #require(CGPDFDocument(pdf.url as CFURL))
  try #require(document.numberOfPages == 4 && result.files.count == 4 && compressed.files.count == 4)
  for (index, id) in expected.enumerated() {
    try CollectionFixture.check(ShelfImages().pixels(result.files[index]), id: id)
    try CollectionFixture.check(ShelfImages().pixels(compressed.files[index]), id: id, compressed: true)
    try CollectionFixture.check(combined, id: id, strip: index)
    let page = try #require(document.page(at: index + 1))
    #expect(page.getBoxRect(.mediaBox).size == CollectionFixture.size)
    let context = try CollectionFixture.canvas(CollectionFixture.size)
    context.clear(CGRect(origin: .zero, size: CollectionFixture.size))
    context.drawPDFPage(page)
    let raster = try #require(context.makeImage())
    try CollectionFixture.check(raster, id: id)
  }
  #expect(board.changeCount == version && board.string(forType: .string) == guardText)
  let copied = try await delivery.copyOriginals(to: board, original: version)
  let items = try #require(board.pasteboardItems)
  try #require(items.count == expected.count)
  for (item, id) in zip(items, expected) {
    let data = try #require(item.data(forType: .png))
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    try CollectionFixture.check(image, id: id)
  }
  try await result.copyPaths(.lines, to: board, original: copied)
  #expect(board.string(forType: .string) == result.files.map(\.path).joined(separator: "\n"))
  batch.shutdown(discard: true)
  #expect(model.shotBatch == nil && model.deck.pages.count == 1)
  #expect(model.shelf.urls == [original] && model.deck.selected == selected)
  #expect(try Data(contentsOf: original) == Data([1, 2, 3]))
}

@MainActor @Test func shotBatchRequiresExplicitRetryForChangedDestination() async throws {
  let model = Model()
  let batch = ShotBatch(model)
  model.shotBatch = batch
  defer { batch.shutdown(discard: true) }
  let png = try await CollectionFixture.sealed(1)
  let startingPage = model.deck.selected
  let first = try batch.begin()
  try model.deck.create()
  try model.deck.select(startingPage)
  await #expect(throws: ShotBatch.Failure.stale) { try await batch.receive(png, ticket: first) }
  #expect(batch.pending == png && batch.count == 0 && model.deck.pages.count == 2)
  let retry = try batch.begin()
  try await batch.receive(png, ticket: retry)
  let closed = try #require(batch.target)
  #expect(batch.count == 1 && batch.pending == nil)
  let late = try batch.begin()
  try model.deck.select(closed)
  try model.deck.close()
  let before = model.deck.selected
  let changed = try await CollectionFixture.sealed(2)
  await #expect(throws: ShotBatch.Failure.changed) { try await batch.receive(changed, ticket: late) }
  #expect(model.shelf.urls.isEmpty && batch.count == 1 && batch.pending == changed)
  batch.dismiss()
  #expect(batch.phase == .hidden && batch.pending == changed)
  batch.resumeRecovery()
  #expect(batch.phase == .interrupted && batch.issue == .changed)
  #expect(throws: ShotBatch.Failure.changed) { try batch.begin() }
  try batch.recoverPage()
  #expect(batch.target != closed && model.deck.selected == before)
  let confirm = try batch.begin()
  try await batch.receive(changed, ticket: confirm)
  #expect(batch.count == 2 && model.shelf.urls.isEmpty)
  #expect(model.deck.pages.last?.shelf.urls == batch.files.map(\.url))
  batch.shutdown(discard: true)
  #expect(!model.deck.recentlyClosed.contains { $0.id == closed })
  #expect(model.deck.pages.count == 2)
}

@MainActor @Test func shotBatchClearingDisplacedReferencesPreservesOtherFiles() async throws {
  let model = Model()
  let batch = ShotBatch(model)
  model.shotBatch = batch
  let original = try await CollectionFixture.sealed(1)
  try await batch.receive(original, ticket: batch.begin())
  let moved = try #require(batch.target)
  let path = try #require(batch.files.first?.url)
  let ticket = try batch.begin()
  try model.deck.select(moved)
  let other = URL(fileURLWithPath: "/synthetic/other.txt")
  model.shelf.urls.append(other)
  await #expect(throws: ShotBatch.Failure.changed) { try await batch.receive(original, ticket: ticket) }
  try batch.recoverPage()
  #expect(model.shelf.urls == [path, other])
  try await batch.receive(original, ticket: batch.begin())
  batch.shutdown(discard: true)
  #expect(model.deck.selected == moved && model.shelf.urls == [other])
  #expect(!FileManager.default.fileExists(atPath: path.path))
}

@MainActor @Test func shotBatchPermissionInterruptionAndTemporaryOwnership() async throws {
  let model = Model()
  let batch = ShotBatch(model)
  model.shotBatch = batch
  let png = try await CollectionFixture.sealed(1)
  try await batch.receive(png, ticket: batch.begin())
  let url = try #require(batch.files.first?.url)
  let interrupted = try batch.begin()
  batch.interrupt(.permission)
  await #expect(throws: CancellationError.self) { try await batch.receive(png, ticket: interrupted) }
  #expect(batch.count == 1 && batch.issue == .permission && batch.phase == .interrupted)
  #expect(FileManager.default.fileExists(atPath: url.path))
  batch.review()
  batch.dismiss()
  #expect(batch.phase == .hidden && batch.count == 1)
  let resumed = try batch.begin()
  batch.suspend()
  batch.cancelSelection(resumed)
  #expect(batch.phase == .hidden && batch.count == 1)
  batch.shutdown(discard: true)
  #expect(!FileManager.default.fileExists(atPath: url.path))
  #expect(model.deck.pages.count == 1 && model.shelf.urls.isEmpty)
}

@MainActor @Test func shotBatchRenamedShelfPreservesItsIdentityAndRejectsReplacedBytes() async throws {
  let model = Model()
  let batch = ShotBatch(model)
  model.shotBatch = batch
  defer { batch.shutdown(discard: true) }
  try await batch.receive(CollectionFixture.sealed(2), ticket: batch.begin())
  try model.deck.select(#require(batch.target))
  try model.deck.edit(name: "周报", pinned: false, list: false, color: 3)
  #expect(model.deck.hasTemporaryShots)
  let original = try #require(batch.files.first?.url)
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  model.shelfActionRunner.services.board = { board }
  #expect(model.runShelfAction(.copy, urls: [original]) { _ in })
  await model.shelfActionRunner.wait()
  let version = board.changeCount
  #expect(board.data(forType: .png) == (try? Data(contentsOf: original)))
  #expect(board.data(forType: .fileURL) == nil)
  let bad = try await CollectionFixture.sealed(1)
  try bad.write(to: original, options: .atomic)
  #expect(ShelfDestination([original], shelf: model.shelf)?.readable() == false)
  for action: ShelfAction in [.copy, .duplicate, .zip, .preview] {
    #expect(!model.runShelfAction(action, urls: [original]) { _ in })
  }
  #expect(board.changeCount == version)
  var preview = ShelfPreview()
  preview.open(original, in: model.shelf, selection: [])
  #expect(preview.current == nil)
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: folder) }
  for output: ShelfComposition.Output? in [nil, .pdf] {
    let job = ShelfImageJob()
    job.begin([original], shelf: model.shelf, output: output)
    job.start(folder)
    await job.task?.value
    #expect(job.result == nil && job.message == ShelfImages.Failure.sourceChanged.message)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
  }
  try model.deck.close()
  #expect(model.deck.hasTemporaryShots)
  batch.shutdown(discard: true)
  #expect(!model.deck.hasTemporaryShots)
  #expect(model.deck.recentlyClosed.contains { $0.name == "周报" && $0.count == 0 })
}

@Test func shotBatchAndSingleImageRejectContentChangedBeforeSealing() throws {
  let directory = try ShelfPromiseDirectory()
  defer { withExtendedLifetime(directory) {} }
  let url = directory.url.appendingPathComponent("shot.png")
  // A nonzero start index and a mismatch after the first MiB exercise the
  // chunk boundary without holding an additional copy of a long screenshot.
  let original = Data(repeating: 17, count: 1024 * 1024 + 25).dropFirst(17)
  try original.write(to: url)
  try ShelfImageInput(url).verifyContents(of: original)
  var other = original
  other[other.endIndex - 1] ^= 1
  try other.write(to: url, options: .atomic)
  let replaced = ShelfImageInput(url)
  try replaced.verify()
  #expect(throws: ShelfImages.Failure.self) { try replaced.verifyContents(of: original) }
}

@MainActor @Test func shotBatchReviewCanRebuildClosedShelfWithoutLosingSelectionOrUndo() async throws {
  let model = Model()
  let batch = ShotBatch(model)
  model.shotBatch = batch
  defer { batch.shutdown(discard: true) }
  for n in 1...3 {
    try await batch.receive(CollectionFixture.sealed(n), ticket: batch.begin())
  }
  batch.review()
  let original = batch.files.map(\.url)
  batch.reverse()
  let ordered = batch.files.map(\.url)
  batch.panelSelection.toggle(ordered[1], in: ordered)
  let closed = try #require(batch.target)
  try model.deck.select(closed)
  try model.deck.close()
  let selected = model.deck.selected
  #expect(batch.needsReviewRecovery)
  batch.move(ordered[1], to: 0)
  #expect(batch.phase == .reviewing && batch.files.map(\.url) == ordered && batch.canUndo)
  #expect(batch.message == ShotBatch.Failure.changed.rawValue)
  try batch.recoverPage()
  #expect(batch.phase == .reviewing && batch.target != closed && !batch.needsReviewRecovery)
  #expect(model.deck.selected == selected && model.shelf.urls.isEmpty)
  #expect(model.deck.pages.last?.shelf.urls == ordered)
  #expect(batch.panelSelection.preview == ordered[1])
  #expect(batch.panelSelection.targets(batch.files).map(\.url) == [ordered[0], ordered[2]])
  #expect(throws: ShotBatch.Failure.stale) { try batch.recoverPage() }
  batch.undo()
  #expect(batch.files.map(\.url) == original && batch.canRedo)
  batch.redo()
  batch.move(ordered[1], to: 0)
  #expect(model.deck.pages.last?.shelf.urls == [ordered[1], ordered[0], ordered[2]])
}

@MainActor @Test func shotBatchNewBatchProtectsRecoverableRemovals() async throws {
  _ = NSApplication.shared
  let model = Model()
  let batch = ShotBatch(model)
  model.shotBatch = batch
  defer { batch.shutdown(discard: true) }
  for id in 1...3 { try await batch.receive(CollectionFixture.sealed(id), ticket: batch.begin()) }
  batch.review()
  let original = batch.files.map(\.url)
  batch.reverse()
  #expect(batch.removedShots.isEmpty)
  batch.remove(original[0])
  batch.reverse()
  batch.remove(original[1])
  #expect(batch.removedShots == Set(original.prefix(2)))
  var prompts = 0
  batch.startNew { alert in
    prompts += 1
    #expect(alert.informativeText.contains("1 张") && alert.informativeText.contains("2 张"))
    return .alertFirstButtonReturn
  }
  #expect(prompts == 1 && model.shotBatch === batch && batch.count == 1 && batch.canUndo)
  batch.startNew { _ in
    batch.undo() // The confirmation no longer refers to the same files.
    return .alertSecondButtonReturn
  }
  #expect(model.shotBatch === batch && batch.count == 2 && batch.removedShots == [original[0]])
  batch.undo()
  batch.undo()
  #expect(batch.removedShots.isEmpty && batch.files.map(\.url) == Array(original.reversed()))
  for file in batch.files { try file.verify() }
}

@MainActor @Test func shotBatchLastRemovalCanBeUndoneAfterChangingPage() async throws {
  let model = Model()
  let batch = ShotBatch(model)
  model.shotBatch = batch
  defer { batch.shutdown(discard: true) }
  try await batch.receive(CollectionFixture.sealed(1), ticket: batch.begin())
  let url = try #require(batch.files.first?.url)
  batch.review()
  batch.remove(url)
  try model.deck.select(#require(batch.target))
  try model.deck.close()
  #expect(batch.count == 0 && batch.canUndo)
  batch.interrupt(.changed)
  try batch.recoverPage()
  batch.cancelSelection(try batch.begin())
  batch.review()
  batch.undo()
  #expect(batch.files.map(\.url) == [url] && model.deck.pages.last?.shelf.urls == [url])
}

@MainActor @Test func shotBatchInterruptedWriteCanRetryTheExactImage() async throws {
  let model = Model()
  let batch = ShotBatch(model)
  model.shotBatch = batch
  defer { batch.shutdown(discard: true) }
  let png = try await CollectionFixture.sealed(2)
  let ticket = try batch.begin()
  let write = Task { @MainActor in try await batch.receive(png, ticket: ticket) }
  write.cancel()
  await #expect(throws: ShotBatch.Failure.stale) { try await write.value }
  #expect(batch.pending == png && batch.count == 0)
  try await batch.receive(try #require(batch.pending), ticket: batch.begin())
  #expect(batch.pending == nil && batch.count == 1)
}

@MainActor @Test func shotBatchRejectsInvalidFilesAndClosedShelves() async throws {
  let model = Model()
  let batch = ShotBatch(model)
  model.shotBatch = batch
  defer { batch.shutdown(discard: true) }
  let bad = try batch.begin()
  await #expect(throws: (any Error).self) { try await batch.receive(Data([1, 2]), ticket: bad) }
  #expect(batch.count == 0 && batch.target == nil && batch.pending == nil && model.deck.pages.count == 1)
  batch.discardPending()
  for _ in 1..<ShelfDeck.maxPages { try model.deck.create() }
  #expect(throws: ShotBatch.Failure.full) { try batch.begin() }
  #expect(model.deck.pages.allSatisfy { $0.shelf.urls.isEmpty })
  try model.deck.close()
  #if DEBUG || PREVIEW_FIXTURES
    model.shelfStorage.previewConflict(true)
    #expect(throws: ShotBatch.Failure.unavailable) { try batch.begin() }
    model.shelfStorage.previewConflict(false)
  #endif
  #expect(!model.shelfStorage.enabled)
}

@Test func shotBatchShadowIsIndependentOfHiddenAlpha() async throws {
  let marks = CollectionFixture.annotations(2)
  let a = try await Capture.regionCanvas(CollectionFixture.frame(2), marks: marks, shadow: true)
  let b = try await Capture.regionCanvas(CollectionFixture.frame(2, secret: true), marks: marks, shadow: true)
  let first = try await Flatten.png(a.image, marks: a.marks)
  let second = try await Flatten.png(b.image, marks: b.marks)
  #expect(first == second)
}

@Test func shotShadowNeverIncludesAnnotationsBeyondTheCapturedContent() async throws {
  for scale in [1, 2] {
    let w = 300 * scale, h = 160 * scale, pad = ShotShadow.margin
    let raw = try CollectionFixture.canvas(CGSize(width: w, height: h))
    raw.setFillColor(gray: 1, alpha: 1)
    raw.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let image = try #require(raw.makeImage())
    let reference = try await ShotShadow.render(image, rectangular: true)
    let blank = try #require(Flatten.image(reference, marks: []))
    let ref = try #require(blank.dataProvider?.data) as Data
    let points = [CGPoint(x: 0.4, y: 1.05), CGPoint(x: 0.7, y: -0.1),
                  CGPoint(x: -0.08, y: 0.6), CGPoint(x: 1.04, y: 0.3)]
    let marks = points.flatMap { p in
      [Mark(ink: .label, points: [p], caption: "private"),
       Mark(ink: .arrow, points: [.init(x: 0.5, y: 0.5), p], weight: 2)]
    }
    let canvas = try await Capture.regionCanvas(image, marks: marks, shadow: true)
    let output = try #require(Flatten.image(canvas.image, marks: canvas.marks))
    let bytes = try #require(output.dataProvider?.data) as Data
    #expect(ref != bytes)
    var diff = 0
    for y in 0..<output.height {
      for x in 0..<output.width where x < pad || x >= w + pad || y < pad || y >= h + pad {
        let index = y * output.bytesPerRow + 4 * x
        if ref[index..<(index + 4)] != bytes[index..<(index + 4)] { diff += 1 }
      }
    }
    #expect(diff == 0)
    let below = Mark(ink: .label, points: [.init(x: 0.4, y: 1.05)], caption: "private")
    let hidden = try await Capture.regionCanvas(image, marks: [below], shadow: true)
    let hiddenImage = try #require(Flatten.image(hidden.image, marks: hidden.marks))
    #expect(try #require(hiddenImage.dataProvider?.data) as Data == ref)
  }
}

@Test func shotEditorReplaysRealMoveAndCropHistoryWithinApprovedPixels() throws {
  let outer = CGRect(x: 100, y: 100, width: 400, height: 240)
  let approved = outer.insetBy(dx: 40, dy: 40)
  let smaller = approved.insetBy(dx: 8, dy: 8)
  var history = MarkHistory()
  var arrow = try #require(CollectionFixture.annotations(3).first)
  arrow.strokeReference = 4
  history.change { $0.append(arrow) }
  history.change { $0[0].points[0].x = 0.4 }
  history.reframe(from: outer, to: approved)
  history.reframe(from: approved, to: smaller)
  history.undo()
  for padding: CGFloat in [0, 40] {
    var editor = history.forEditor(content: approved.size, padding: padding)
    let width = approved.width + 2 * padding
    #expect(editor.crop == nil && editor.canRedo)
    let current = try #require(editor.marks.first)
    #expect(abs(current.points[0].x * width - (120 + padding)) < 0.001)
    editor.undo()
    let original = try #require(editor.marks.first)
    #expect(abs(original.points[0].x * width - (40 + padding)) < 0.001)
    #expect(editor.crop == nil)
    editor.undo()
    #expect(editor.marks.isEmpty && !editor.canUndo)
    editor.redo()
    editor.redo()
    editor.redo()
    #expect(editor.crop == smaller.offsetBy(dx: -approved.minX + padding, dy: -approved.minY + padding))
    #expect(editor.marks.count == 1 && !editor.canRedo)
  }
}

@Test func shotBatchMixedScaleCropKeepsSingleSourcePixel() async throws {
  let screen = ShotDisplay(id: 10, frame: CGRect(x: -200, y: 160, width: 200, height: 120),
    quartz: CGRect(x: -200, y: -160, width: 200, height: 120), scale: 1)
  let region = try ShotArea(CGRect(x: 0.5, y: 1, width: 199.5, height: 118.5), on: screen, pixelScale: 2)
  #expect(region.geometry.width == 399 && region.geometry.height == 237)
  let frozen = SelectionStill(image: try CollectionFixture.frame(1), canvas: screen.quartz, scale: 2, window: true)
  let crop = try await frozen.output(region, marked: true)
  #expect(crop.width == 399 && crop.height == 237)
}

@MainActor @Test func shotBatchClipboardTracksOnlyConfirmedInPlaceWrites() {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  var guardCopy = ShotClipboard(board)
  #expect(guardCopy.commit(Data([1]), didWrite: { guardCopy = ShotClipboard(board, original: $0) }) == .copied)
  #expect(guardCopy.commit(Data([2])) == .copied)
  board.clearContents()
  board.setString("external", forType: .string)
  #expect(guardCopy.commit(Data([3])) == .changed)
  #expect(board.string(forType: .string) == "external")
}
