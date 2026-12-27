import AppKit
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Testing

@testable import Qiqiao

private func scrollFrame(offset: Int, height: Int = 557, width: Int = 529,
  p3: Bool = false, noise: Bool = false, markedTail: Bool = false) throws -> CGImage {
  let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue |
    CGImageAlphaInfo.premultipliedFirst.rawValue)
  let space = try #require(CGColorSpace(name: p3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB))
  let rowBytes = width * 4 + 12
  return try ScrollPixels.make(width: width, height: height, stride: rowBytes, space: space, info: info) { data in
    var random = UInt64(47)
    for y in 0..<height {
      let row = (data + y * rowBytes).assumingMemoryBound(to: UInt8.self)
      let line = y + offset
      var seed = UInt64(line + 1) &* 6364136223846793005 &+ 1442695040888963407
      for x in 0..<width {
        if x.isMultiple(of: 14) { seed = seed &* 2862933555777941757 &+ 3037000493 }
        if noise { random = random &* 6364136223846793005 &+ 1; seed = random }
        let alpha: UInt8 = x < 7 ? 0 : x < 18 ? 128 : 255
        for channel in 0..<3 {
          row[x * 4 + channel] = min(UInt8(truncatingIfNeeded: seed >> (32 + channel * 8)), alpha)
        }
        row[x * 4 + 3] = alpha
        if markedTail && y >= 490 && (120..<220).contains(x) {
          row[x * 4] = 0
          row[x * 4 + 1] = 0
          row[x * 4 + 2] = 255
        }
      }
      for x in width * 4..<rowBytes { row[x] = 219 }
    }
  }
}

private func scrollRGBA(_ image: CGImage) throws -> Data {
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
    bitsPerComponent: 8, bytesPerRow: image.width * 4,
    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.setBlendMode(.copy)
  context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  return Data(bytes: try #require(context.data), count: image.width * image.height * 4)
}

@Test(arguments: [false, true])
func scrollArchivePreservesPaddedP3CropsAndNoisyFrames(noise: Bool) throws {
  let parent = try scrollFrame(offset: 11, height: 794, width: 615, p3: true, noise: noise)
  let crop = try #require(parent.cropping(to: CGRect(x: 3, y: 93, width: 529, height: 557)))
  let restored = try ScrollArchive(crop).image()
  #expect(restored.colorSpace?.isWideGamutRGB == true)
  #expect(try scrollRGBA(restored) == scrollRGBA(crop))
  let reader = try ScrollArchive(crop).cropSource()
  #expect(reader.colorSpace?.isWideGamutRGB == true)
  let section = CGRect(x: 12, y: 171, width: 477, height: 345)
  let actual = try #require(reader.cropping(to: section))
  let expected = try #require(crop.cropping(to: section))
  #expect(try scrollRGBA(actual) == scrollRGBA(expected))
}

@Test func scrollArchiveStreamingSeamsMatchEditableOutputAndRetry() async throws {
  var canvas = ScrollCanvas()
  for y in [234, 117, 0, 117, 234, 351, 468, 585] {
    try canvas.append(scrollFrame(offset: y))
  }
  let expected = try scrollRGBA(scrollFrame(offset: 0, height: 1142))
  #expect(try scrollRGBA(canvas.rendered()) == expected)
  // Cancelling a restore cannot consume the cached viewport or a strip.
  let snapshot = canvas
  var retry = await Task {
    var value = snapshot
    withUnsafeCurrentTask { $0?.cancel() }
    let didUndo = value.undo()
    #expect(!didUndo)
    return value
  }.value
  #expect(retry.height == canvas.height && retry.position == canvas.position && retry.canUndo)
  let didUndo = retry.undo()
  #expect(didUndo)
  #expect(retry.height == 1025 && retry.position == 468)
  try retry.append(scrollFrame(offset: 585))
  let png = try await retry.png()
  let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
  let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  #expect(try scrollRGBA(image) == expected)
  #expect(try scrollRGBA(retry.rendered()) == expected)
}

@Test func scrollArchiveReleasesFirstSurfaceAfterUndoWindowAndKeepsTheTopEdge() throws {
  var canvas = ScrollCanvas()
  weak var initial: CGImage?
  try autoreleasepool {
    let first = try scrollFrame(offset: 0)
    initial = first
    try canvas.append(first)
    try canvas.append(scrollFrame(offset: 117))
    let restored = canvas.undo()
    #expect(restored && canvas.last === first)
    try canvas.append(scrollFrame(offset: 117))
  }
  #expect(initial != nil)
  for index in 2...18 { try canvas.append(scrollFrame(offset: index * 117)) }
  #expect(initial == nil)
  let expected = try scrollRGBA(scrollFrame(offset: 0, height: 557 + 18 * 117))
  #expect(try scrollRGBA(canvas.rendered()) == expected)
}

@Test func scrollDocumentSharesFullResolutionWithConcurrentReaders() async throws {
  var canvas = ScrollCanvas()
  for i in 0...16 { try canvas.append(scrollFrame(offset: i * 117)) }
  let doc = try await canvas.finish()
  let expected = try canvas.rendered()
  #expect(try scrollRGBA(doc) == scrollRGBA(expected))
  let region = CGRect(x: 5, y: 230, width: 403, height: 1835)
  let cropped = try #require(doc.cropping(to: region))
  let reference = try #require(expected.cropping(to: region))
  let marks = [Mark(ink: .mosaic, points: [CGPoint(x: 0.13, y: 0.1), CGPoint(x: 0.88, y: 0.46)]),
               Mark(ink: .redact, points: [CGPoint(x: 0.1, y: 0.42), CGPoint(x: 0.32, y: 0.91)])]
  async let rendered = Flatten.png(cropped, marks: marks)
  try await withThrowingTaskGroup(of: Bool.self) { group in
    for top in [0, 243, 515, 912, 1066, 1477] {
      group.addTask {
        let box = CGRect(x: 3, y: top, width: 397, height: 347)
        guard let actual = cropped.cropping(to: box), let wanted = reference.cropping(to: box) else { return false }
        return try scrollRGBA(actual) == scrollRGBA(wanted)
      }
    }
    for try await matches in group { #expect(matches) }
  }
  let bytes = try await rendered
  let normal = try await Flatten.png(reference, marks: marks)
  #expect(bytes == normal)
  // Change only the underlying private pixels, crossing several archive and
  // encoder boundaries. The cropped editor export must be byte-for-byte stable.
  let w = expected.width, h = expected.height
  let altered = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
    bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  altered.setBlendMode(.copy)
  altered.draw(expected, in: CGRect(x: 0, y: 0, width: w, height: h))
  altered.translateBy(x: region.minX, y: CGFloat(h) - region.minY)
  altered.scaleBy(x: 1, y: -1)
  altered.setFillColor(red: 1, green: 0, blue: 1, alpha: 1)
  altered.fill(CGRect(x: 79, y: 215, width: 224, height: 540))
  altered.fill(CGRect(x: 60, y: 915, width: 45, height: 529))
  let replacement = try #require(altered.makeImage())
  let changed = try ScrollDocument.image(width: w, height: h, blocks: ScrollArchive(replacement).rgbaBlocks())
  let secret = try #require(changed.cropping(to: region))
  #expect(try scrollRGBA(secret) != scrollRGBA(cropped))
  let masked = try await Flatten.png(secret, marks: marks, isScroll: true)
  #expect(masked == bytes)
  let preview = try #require(try await ScrollDocument.preview(doc))
  #expect(preview.width == 265 && preview.height == 1215)
  let last = try #require(preview.cropping(to: CGRect(x: 264, y: 1214, width: 1, height: 1)))
  #expect(try scrollRGBA(last).last == 255)
}

@Test func scrollDocumentPreviewHasNoBandSeamsAndKeepsCropOrigin() async throws {
  let frame = try scrollFrame(offset: 0, height: 2064, width: 544)
  let blocks = try ScrollArchive(frame).rgbaBlocks()
  let source = try ScrollDocument.image(width: 544, height: 2064, blocks: blocks)
  let preview = try #require(try await ScrollDocument.preview(source))
  func bitmap(_ w: Int, _ h: Int) throws -> CGContext {
    let context = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
      bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.interpolationQuality = .medium
    return context
  }
  let whole = try bitmap(272, 1032)
  whole.draw(frame, in: CGRect(x: 0, y: 0, width: 272, height: 1032))
  let full = try #require(whole.makeImage())
  #expect(try scrollRGBA(preview) == scrollRGBA(full))
  let size = CGSize(width: 544, height: 2064)
  let crop = CGRect(x: 16, y: 60, width: 392, height: 520)
  let result = try bitmap(196, 260)
  #expect(ScrollDocument.drawPreview(preview, size: size, crop: crop,
    in: CGRect(x: 0, y: 0, width: 196, height: 260), context: result))
  let reduced = try #require(result.makeImage())
  let target = try #require(full.cropping(to: CGRect(x: 8, y: 30, width: 196, height: 260)))
  #expect(try scrollRGBA(reduced) == scrollRGBA(target))
  #expect(!ScrollDocument.drawPreview(preview, size: size, crop: crop, in: crop, context: result))
}

@Test func scrollDocumentRejectsIncompleteOrUnreadableBlocks() throws {
  let missing = ScrollArchive.Block(count: 12, data: Data(repeating: 9, count: 12))
  let invalid = ScrollArchive.Block(count: 16, data: Data())
  for block in [missing, invalid] {
    #expect(throws: StitchError.render) {
      try ScrollDocument.image(width: 2, height: 2, blocks: [block])
    }
  }
}

@MainActor @Test func scrollDocumentExportFollowsTheOriginalAcrossCropAndReselection() throws {
  let activity = EditorActivity()
  let original = try scrollFrame(offset: 7)
  let other = try scrollFrame(offset: 7)
  let region = CGRect(x: 3, y: 17, width: 511, height: 507)
  let initial = EditorCrop(original, rect: nil)
  let selected = EditorCrop(original, rect: region)
  let replacement = EditorCrop(other, rect: region)
  #expect(activity.exportSource(initial)?.isScroll == false)
  activity.scrollSource = original
  #expect(activity.exportSource(initial)?.isScroll == true)
  let pending = try #require(activity.exportSource(selected))
  #expect(pending.isScroll && pending.image !== original)
  #expect(pending.image.width == 511 && pending.image.height == 507)
  #expect(activity.exportSource(replacement)?.isScroll == false)
  #expect(activity.exportSource(selected)?.isScroll == true)
  #expect(activity.exportSource(EditorCrop(original, rect: .zero)) == nil)
  activity.scrollSource = nil
  #expect(pending.isScroll && activity.exportSource(initial)?.isScroll == false)
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["QQ_LONG_LARGE"] == "1"))
func scrollDocumentLargeCroppedPNGRequiresAnIdentifiedLongCapture() async throws {
  // A 51.2 MP document and a >50 MP crop, without a large decoded fixture.
  let tile = try ScrollPixels.make(width: 1024, height: 125, stride: 4096,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    info: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)) {
      memset($0, 255, 4096 * 125)
    }
  let blocks = try ScrollArchive(tile).rgbaBlocks()
  let image = try ScrollDocument.image(width: 1024, height: 50_000,
    blocks: Array(repeating: blocks, count: 400).flatMap { $0 })
  let crop = EditorCrop(image, rect: CGRect(x: 6, y: 16, width: 1012, height: 49_968))
  let activity = EditorActivity()
  let source = try #require(activity.exportSource(crop))
  try #require(!source.isScroll && source.image.width * source.image.height > 50_000_000)
  do {
    _ = try await EditorExport.encode(source.image, marks: [], options: ShelfImages())
    Issue.record("普通编辑器输入不得越过像素上限")
  } catch let failure as CocoaError {
    #expect(failure.code == .fileWriteUnknown)
  }
  activity.scrollSource = image
  let allowed = try #require(activity.exportSource(crop))
  try #require(allowed.isScroll)
  let mask = Mark(ink: .redact, points: [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.8, y: 0.7)])
  let png = try await EditorExport.encode(allowed.image, marks: [mask], options: ShelfImages(),
                                          isScroll: allowed.isScroll)
  let sourcePNG = try #require(CGImageSourceCreateWithData(png as CFData, nil))
  let properties = try #require(CGImageSourceCopyPropertiesAtIndex(sourcePNG, 0, nil) as? [CFString: Any])
  #expect(properties[kCGImagePropertyPixelWidth] as? Int == 1012)
  #expect(properties[kCGImagePropertyPixelHeight] as? Int == 49_968)
  #expect(CGImageSourceGetStatus(sourcePNG) == .statusComplete)
  do {
    _ = try await EditorExport.encode(allowed.image, marks: [], options: ShelfImages(format: .jpeg),
                                      isScroll: allowed.isScroll)
    Issue.record("非流式格式不得扩大像素上限")
  } catch let failure as CocoaError {
    #expect(failure.code == .fileWriteUnknown)
  }
  let fm = FileManager.default
  let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? fm.removeItem(at: directory) }
  let preview = EditorPreview(directory: directory)
  var file: URL?
  try await preview.handoff(allowed.image, marks: [mask], isScroll: allowed.isScroll) { url in
    file = url
    #expect((try? Data(contentsOf: url)) == png)
  }
  let sent = try #require(file)
  preview.close()
  #expect(!fm.fileExists(atPath: sent.path))
}

@Test func scrollArchiveOnlyFoldsIdenticalPendingFrames() async throws {
  let feed = ScrollFrames(width: 529, height: 557)
  let first = ScrollArchive(try scrollFrame(offset: 0))
  let duplicate = ScrollArchive(try scrollFrame(offset: 0))
  let moved = ScrollArchive(try scrollFrame(offset: 117))
  let color = ScrollArchive(try scrollFrame(offset: 0, p3: true))
  let mark = ScrollArchive(try scrollFrame(offset: 0, markedTail: true))
  try #require(first.matchesPackedFrame(duplicate))
  #expect(!first.matchesPackedFrame(moved))
  #expect(!first.matchesPackedFrame(mark))
  #expect(!first.matchesPackedFrame(color))
  // More samples than queue slots. The trip away and back, a local
  // repaint and a different color space must all survive.
  for item in [first, moved, duplicate, color, mark] {
    for _ in 0..<8 { feed.receive(item) }
  }
  feed.finishAfterPendingFrames()
  var received = [ScrollArchive]()
  for try await sample in feed.samples { received.append(sample.image) }
  try #require(received.count == 5)
  for (a, b) in zip(received, [first, moved, first, color, mark]) {
    #expect(a.matchesPackedFrame(b))
  }
}

@Test func stationaryMatchCannotEndAStreamWithNewerMotionOrAQueuedReturn() async throws {
  let feed = ScrollFrames(width: 529, height: 557)
  let first = ScrollArchive(try scrollFrame(offset: 0))
  let moved = ScrollArchive(try scrollFrame(offset: 117))
  let next = ScrollArchive(try scrollFrame(offset: 234))
  var iterator = feed.samples.makeAsyncIterator()
  feed.receive(first)
  let matched = try #require(try await iterator.next())
  // A queued trip away and back looks pixel-identical to the stale match.
  feed.receive(moved)
  feed.receive(first)
  let stoppedEarly = await feed.finishIfLatest(matched)
  #expect(!stoppedEarly)
  feed.receive(next)
  feed.finishAfterPendingFrames()
  for expected in [moved, first, next] {
    let sample = try #require(try await iterator.next())
    #expect(sample.image.matchesPackedFrame(expected))
  }
  let end = try await iterator.next()
  #expect(end == nil)
}

@Test func confirmedLatestMatchEndsBeforeAnotherRepaint() async throws {
  let feed = ScrollFrames(width: 529, height: 557)
  feed.receive(ScrollArchive(try scrollFrame(offset: 0)))
  var iterator = feed.samples.makeAsyncIterator()
  let matched = try #require(try await iterator.next())
  let stopped = await feed.finishIfLatest(matched)
  #expect(stopped)
  feed.receive(ScrollArchive(try scrollFrame(offset: 117)))
  feed.finishAfterPendingFrames()
  let end = try await iterator.next()
  #expect(end == nil)
}

@Test func scrollArchiveDrainsBurstAfterScreenBufferReuseWithoutGaps() async throws {
  let w = 529, h = 557
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  var pixelBuffer: CVPixelBuffer?
  let status = CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA,
    [kCVPixelBufferBytesPerRowAlignmentKey: 256] as CFDictionary, &pixelBuffer)
  try #require(status == kCVReturnSuccess)
  let buffer = try #require(pixelBuffer)
  CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
  let stride = CVPixelBufferGetBytesPerRow(buffer)
  try #require(stride > w * 4)
  func write(_ image: CGImage?) throws {
    try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let base = try #require(CVPixelBufferGetBaseAddress(buffer))
    memset(base, 211, stride * h)
    guard let image else { return }
    let c = try #require(CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: stride,
      space: space, bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue))
    c.setBlendMode(.copy)
    c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    c.flush()
  }
  let feed = ScrollFrames(width: w, height: h)
  let count = ScrollFrames.capacity(width: w, height: h)
  try #require(count == 12)
  // Simulate a stalled matcher. The producer must be able to return the
  // very same surface to ScreenCaptureKit after every call.
  for i in 0..<count {
    try write(scrollFrame(offset: i * 117))
    feed.receive(try #require(ScrollFrames.copyImage(buffer)))
  }
  try write(nil)
  feed.finishAfterPendingFrames()
  var canvas = ScrollCanvas()
  var received = 0
  for try await sample in feed.samples {
    canvas = try await canvas.adding(sample.image)
    try #require(canvas.position == received * 117)
    #expect(canvas.last?.bytesPerRow == w * 4)
    received += 1
  }
  try #require(received == count && canvas.count == count)
  let height = h + (count - 1) * 117
  let expected = try scrollRGBA(scrollFrame(offset: 0, height: height))
  #expect(try scrollRGBA(canvas.rendered()) == expected)
  let editable = try await canvas.finish()
  #expect(try scrollRGBA(editable) == expected)
}

@MainActor @Test(arguments: [false, true])
func scrollArchivePermissionLossStopsAndRequiresExplicitResume(streamError: Bool) async throws {
  let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
  let model = Model(clipDefaults: defaults, menuDefaults: defaults)
  let session = LongCapture(model: model, screen: try #require(NSScreen.main))
  model.scrolling = session
  defer { session.close() }
  let first = try scrollFrame(offset: 0)
  let next = try scrollFrame(offset: 117)
  _ = try await session.collect(first) { true }
  if streamError {
    // Losing access takes precedence over an older alignment warning.
    do { _ = try await session.collect(scrollFrame(offset: 900)) { true } }
    catch StitchError.ambiguous {}
    try #require(session.reconnecting)
  }
  let blocked = ScrollFrames(width: first.width, height: first.height)
  var stops = 0
  @MainActor final class Permission { var granted = false }
  let permission = Permission()
  session.listen(to: blocked, allowed: { permission.granted }, onStop: {
    stops += 1
    blocked.finishAfterPendingFrames()
  })
  if streamError { blocked.fail(StitchError.render) }
  else { blocked.receive(next) }
  let pause = try #require(session.pauseAfterPendingFrames())
  await pause.value
  #expect(stops == 1 && session.partial && session.paused)
  #expect(session.hint.contains("录屏授权") && session.hint.contains("继续"))
  #expect(model.scrolling === session && session.stitch.last === first)
  permission.granted = true
  blocked.receive(next)
  await Task.yield()
  #expect(session.paused && session.stitch.height == first.height)
  // A new explicitly resumed feed can reconnect. No real stream is opened.
  let recovery = ScrollFrames(width: first.width, height: first.height)
  session.listen(to: recovery, allowed: { permission.granted }, onStop: { stops += 1 })
  session.resume()
  recovery.receive(next)
  let finish = try #require(session.pauseAfterPendingFrames())
  await finish.value
  #expect(stops == 2 && !session.partial && session.paused)
  #expect(session.stitch.height == first.height + 117)
  let expected = try scrollRGBA(scrollFrame(offset: 0, height: first.height + 117))
  #expect(try scrollRGBA(session.stitch.rendered()) == expected)
  session.close()
  #expect(model.scrolling == nil && session.stitch.count == 0)
}

@MainActor @Test func scrollArchiveNoFinalCallbackStillChecksPermissionBeforeCopy() async throws {
  let model = Model()
  let session = LongCapture(model: model, screen: try #require(NSScreen.main))
  model.scrolling = session
  let board = NSPasteboard.withUniqueName()
  defer { session.close(); board.releaseGlobally() }
  let first = try scrollFrame(offset: 0)
  _ = try await session.collect(first) { true }
  let feed = ScrollFrames(width: first.width, height: first.height)
  let initial = board.clearContents()
  try #require(board.setString("keep", forType: .string))
  @MainActor final class Grant { var active = true; var checks = 0 }
  let grant = Grant()
  var stops = 0
  session.listen(to: feed, allowed: { grant.checks += 1; return grant.active }, onStop: { stops += 1 })
  let finish = try #require(session.finish(.copy(ShotClipboard(board))) { _ in Issue.record("unexpected copy") })
  try await Task.sleep(for: .milliseconds(20))
  grant.active = false
  await finish.value
  #expect(stops == 1 && grant.checks >= 1)
  #expect(session.paused && session.partial && !session.draining && !session.exporting)
  #expect(session.hint.contains("录屏授权") && session.stitch.height == first.height)
  #expect(board.changeCount == initial && board.string(forType: .string) == "keep")
  let confirm = try #require(session.finish(.copy(ShotClipboard(board))) { _ in })
  await confirm.value
  #expect(model.scrolling == nil)
  let png = try #require(board.data(forType: .png))
  let image = try #require(NSBitmapImageRep(data: png))
  #expect(image.pixelsHigh == first.height)
}

@MainActor @Test(arguments: [0,1,18])
func scrollArchiveBurstBeyondCapacityNeverSilentlyDropsAnExcursion(extra: Int) async throws {
  let model = Model()
  let session = LongCapture(model: model, screen: try #require(NSScreen.main))
  model.scrolling = session
  let board = NSPasteboard.withUniqueName()
  defer { session.close(); board.releaseGlobally() }
  let first = try scrollFrame(offset: 0)
  let next = try scrollFrame(offset: 117)
  _ = try await session.collect(first) { true }
  let feed = ScrollFrames(width: first.width, height: first.height)
  let n = ScrollFrames.capacity(width: first.width, height: first.height)
  let original = board.clearContents()
  try #require(board.setString("keep", forType: .string))
  var stopped = 0
  session.listen(to: feed, allowed: { true }, onStop: { stopped += 1 })
  // Fill the producer queue before the MainActor is available to drain it.
  // The first sample is the only proof that the page bottom was visited.
  feed.receive(next)
  for _ in 1..<(n + extra) { feed.receive(first) }
  let finish = try #require(session.finish(.copy(ShotClipboard(board))) { _ in })
  await finish.value
  #expect(stopped == 1)
  if extra > 0 {
    #expect(board.changeCount == original && board.string(forType: .string) == "keep")
    #expect(session.paused && session.partial && !session.exporting && session.hint.contains("滚动过快"))
    #expect(session.stitch.height == first.height + 117)
    let confirm = try #require(session.finish(.copy(ShotClipboard(board))) { _ in })
    await confirm.value
  }
  let png = try #require(board.data(forType: .png))
  let image = try #require(NSBitmapImageRep(data: png)?.cgImage)
  #expect(model.scrolling == nil && image.height == first.height + 117)
  let expected = try scrollRGBA(scrollFrame(offset: 0, height: first.height + 117))
  #expect(try scrollRGBA(image) == expected)
}

@MainActor @Test(arguments: [false, true])
func scrollArchiveSpaceOrDisplayChangeRetainsOnlyCommittedRows(paused: Bool) async throws {
  let model = Model()
  let session = LongCapture(model: model, screen: try #require(NSScreen.main))
  model.scrolling = session
  let board = NSPasteboard.withUniqueName()
  defer { session.close(); board.releaseGlobally() }
  let first = try scrollFrame(offset: 0)
  _ = try await session.collect(first) { true }
  _ = try await session.collect(scrollFrame(offset: 117)) { true }
  let feed = ScrollFrames(width: first.width, height: first.height)
  let initial = board.clearContents()
  try #require(board.setString("keep", forType: .string))
  var stops = 0
  session.listen(to: feed, allowed: { true }, onStop: { stops += 1 })
  let active: Task<Void, Never>?
  if paused {
    let pause = try #require(session.pauseAfterPendingFrames())
    await pause.value
    active = nil
  } else {
    let finish = try #require(session.finish(.copy(ShotClipboard(board))) { _ in Issue.record("unexpected copy") })
    active = finish
    try await Task.sleep(for: .milliseconds(5))
  }
  session.interrupted(Notification(name: paused ? NSApplication.didChangeScreenParametersNotification
    : NSWorkspace.activeSpaceDidChangeNotification))
  feed.receive(try scrollFrame(offset: 234))
  await active?.value
  session.interrupted(Notification(name: NSWorkspace.sessionDidResignActiveNotification))
  session.interrupted(Notification(name: NSWorkspace.screensDidSleepNotification))
  session.interrupted(Notification(name: NSWorkspace.screensDidWakeNotification))
  session.interrupted(Notification(name: NSWorkspace.sessionDidBecomeActiveNotification))
  session.resume() // Synthetic sessions lack the original window. Do not retarget.
  #expect(model.scrolling === session && session.paused && session.partial && !session.automatic)
  #expect(!session.exporting && !session.draining && session.stitch.height == first.height + 117)
  #expect(board.changeCount == initial && board.string(forType: .string) == "keep")
  let confirm = try #require(session.finish(.copy(ShotClipboard(board))) { _ in })
  await confirm.value
  let png = try #require(board.data(forType: .png))
  #expect(stops == 1 && model.scrolling == nil && session.stitch.count == 0)
  #expect(try #require(NSBitmapImageRep(data: png)).pixelsHigh == first.height + 117)
}

@MainActor @Test(arguments: [0,117])
func scrollArchiveReturningToOldViewportCannotHideAMissedTail(distance: Int) async throws {
  let model = Model(), board = NSPasteboard.withUniqueName()
  let session = LongCapture(model: model, screen: try #require(NSScreen.main))
  model.scrolling = session
  defer { session.close(); board.releaseGlobally() }
  let origin = try scrollFrame(offset: 0)
  let near = try scrollFrame(offset: distance), far = try scrollFrame(offset: 900)
  _ = try await session.collect(origin) { true }
  let initial = board.clearContents()
  try #require(board.setString("keep", forType: .string))
  let feed = ScrollFrames(width: origin.width, height: origin.height)
  session.listen(to: feed, allowed: { true }, onStop: {})
  let export = try #require(session.finish(.copy(ShotClipboard(board))) { _ in Issue.record("silent partial") })
  if distance != 0 { feed.receive(near) }
  feed.receive(far)
  feed.receive(near)
  await export.value
  #expect(board.changeCount == initial && board.string(forType: .string) == "keep")
  #expect(model.scrolling === session && session.paused && session.partial && session.reconnecting)
  #expect(session.stitch.height == origin.height + distance && session.hint.contains("未接上"))
  // A fresh, explicitly resumed stream can reconnect without losing the
  // previously joined segment. This also checks that the gap flag isn't sticky.
  let recovery = ScrollFrames(width: origin.width, height: origin.height)
  session.listen(to: recovery, allowed: { true }, onStop: {})
  session.resume()
  recovery.receive(try scrollFrame(offset: distance + 117))
  let pause = try #require(session.pauseAfterPendingFrames())
  await pause.value
  #expect(session.paused && !session.partial && session.stitch.height == origin.height + distance + 117)
}

@MainActor @Test func scrollArchiveResumeCannotPublishBeforeAFirstSample() async throws {
  let board = NSPasteboard.withUniqueName(), model = Model()
  let session = LongCapture(model: model, screen: try #require(NSScreen.main))
  model.scrolling = session
  defer { session.close(); board.releaseGlobally() }
  _ = try await session.collect(scrollFrame(offset: 0)) { true }
  session.pause("已暂停")
  let revision = board.clearContents()
  session.resume()
  #expect(session.restoring && session.hint.contains("正在恢复"))
  // Invoke the stale command on this actor turn, before startup can run.
  let finish = session.finish(.copy(ShotClipboard(board))) { _ in Issue.record("premature copy") }
  await finish?.value
  #expect(finish == nil && session.paused && session.partial && !session.restoring)
  #expect(board.changeCount == revision && session.stitch.height == 557)
  let confirmed = try #require(session.finish(.copy(ShotClipboard(board))) { _ in })
  await confirmed.value
  #expect(model.scrolling == nil && board.data(forType: .png) != nil)
}

enum RestoredScrollSource: CaseIterable, Sendable {
  case original, changed, returned, returnedWithNextFrame, unknown
}

@MainActor @Test(arguments: RestoredScrollSource.allCases)
func scrollArchiveRestoredStreamKeepsCheckingWindowIdentity(scenario: RestoredScrollSource) async throws {
  @MainActor final class Source {
    var current = ScrollTarget(pid: 67, window: 402, bounds: CGRect(x: 21, y: 38, width: 529, height: 557))
  }
  let source = Source(), model = Model(), board = NSPasteboard.withUniqueName()
  let session = LongCapture(model: model, screen: try #require(NSScreen.main), locate: { _, _ in source.current })
  model.scrolling = session
  defer { session.close(); board.releaseGlobally() }
  let first = try scrollFrame(offset: 0), second = try scrollFrame(offset: 117)
  let initial = ScrollFrames(width: first.width, height: first.height)
  session.listen(to: initial, selected: source.current, allowed: { true }, onStop: {})
  initial.receive(first, from: source.current)
  initial.receive(second, from: source.current)
  let stop = try #require(session.pauseAfterPendingFrames())
  await stop.value
  try #require(session.stitch.height == 674)
  session.interrupted(Notification(name: NSWorkspace.activeSpaceDidChangeNotification))
  let feed = ScrollFrames(width: first.width, height: first.height)
  session.listen(to: feed, allowed: { true }, onStop: {})
  session.resume()
  feed.receive(second, from: source.current)
  let timeout = ContinuousClock.now + .seconds(3)
  while session.partial && ContinuousClock.now < timeout { try await Task.sleep(for: .milliseconds(5)) }
  try #require(!session.partial && !session.paused)
  let revision = board.clearContents()
  let original = source.current
  if scenario != .original { source.current = ScrollTarget(pid: 67, window: 403, bounds: original.bounds) }
  // No actor suspension between B entering the queue and A returning.
  // A hit test at consumption will report A on both sides of the matcher.
  feed.receive(try scrollFrame(offset: 234, markedTail: true), from: scenario == .unknown ? nil : source.current)
  if scenario != .changed { source.current = original }
  if scenario == .returnedWithNextFrame { feed.receive(second, from: original) }
  let finish = try #require(session.finish(.copy(ShotClipboard(board))) { _ in })
  await finish.value
  if scenario != .original {
    #expect(session.stitch.height == 674 && session.partial && session.paused)
    #expect(board.changeCount == revision && board.data(forType: .png) == nil)
  } else {
    let bytes = try #require(board.data(forType: .png))
    let image = try #require(NSBitmapImageRep(data: bytes)?.cgImage)
    #expect(image.height == 791)
    let tail = try #require(image.cropping(to: CGRect(x: 120, y: 724, width: 100, height: 67)))
    let rgba = try scrollRGBA(tail)
    #expect(stride(from: 0, to: rgba.count, by: 4).allSatisfy {
      rgba[$0] == 255 && rgba[$0 + 1] == 0 && rgba[$0 + 2] == 0 && rgba[$0 + 3] == 255
    })
  }
}

@MainActor @Test func scrollArchiveDelayedPauseCannotStopTheNextSession() throws {
  let screen = try #require(NSScreen.main)
  let model = Model(), previous = LongCapture(model: model, screen: screen)
  model.scrolling = previous
  previous.close()
  let replacement = LongCapture(model: model, screen: screen)
  model.scrolling = replacement
  defer { replacement.close() }
  model.wheel.setLongCaptureBypass(true)
  #expect(previous.pauseAfterPendingFrames() == nil)
  #expect(model.scrolling === replacement && model.wheel.longCaptureBypass)
}

@MainActor @Test(arguments: [true, false])
func scrollArchiveRevocationAtMergeOrDeliveryNeverPublishes(whileMatching: Bool) async throws {
  let model = Model(), board = NSPasteboard.withUniqueName()
  let session = LongCapture(model: model, screen: try #require(NSScreen.main))
  model.scrolling = session
  defer { session.close(); board.releaseGlobally() }
  let first = try scrollFrame(offset: 0), next = try scrollFrame(offset: 117)
  _ = try await session.collect(first) { true }
  let version = board.clearContents()
  try #require(board.setString("kept", forType: .string))
  let feed = ScrollFrames(width: first.width, height: first.height)
  @MainActor final class Permission { var observations = 0; var finished = false }
  let grant = Permission()
  session.listen(to: feed, allowed: {
    grant.observations += 1
    return whileMatching ? grant.observations == 1 : !grant.finished
  }, onStop: { grant.finished = true })
  if whileMatching { feed.receive(next) }
  let finish = try #require(session.finish(.copy(ShotClipboard(board))) { _ in Issue.record("unexpected copy") })
  await finish.value
  #expect(grant.observations >= 2 && grant.finished)
  #expect(model.scrolling === session && session.paused && !session.exporting && session.partial)
  #expect(session.stitch.height == first.height && session.hint.contains("录屏授权"))
  #expect(board.changeCount == version && board.string(forType: .string) == "kept")
}
