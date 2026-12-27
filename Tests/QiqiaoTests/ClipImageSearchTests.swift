import AppKit
import Darwin
import ImageIO
import os
import Testing
@testable import Qiqiao

private func renderTextImage(lines: [String], width: Int = 800, height: Int = 240, fontSize: CGFloat = 34) -> Data {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  NSColor.white.setFill()
  NSRect(x: 0, y: 0, width: width, height: height).fill()
  let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
    .foregroundColor: NSColor.black,
  ]
  let spacing = CGFloat(height) / CGFloat(max(1, lines.count + 1))
  for (i, line) in lines.enumerated() {
    let y = CGFloat(height) - spacing * CGFloat(i + 1) - fontSize * 0.5
    NSString(string: line).draw(at: NSPoint(x: 36, y: max(12, y)), withAttributes: attrs)
  }
  NSGraphicsContext.restoreGraphicsState()
  return rep.representation(using: .png, properties: [:])!
}

private func currentResidentMemoryMB() -> Double {
  var info = mach_task_basic_info()
  var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
  let kr = withUnsafeMutablePointer(to: &info) {
    $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
      task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
    }
  }
  guard kr == KERN_SUCCESS else { return 0 }
  return Double(info.resident_size) / (1024 * 1024)
}

@MainActor
private func makeImageClip(_ png: Data, source: String = "Screenshot") throws -> Clip {
  try #require(Clip.assemble([[NSPasteboard.PasteboardType.png.rawValue: png]], source: source))
}

@MainActor
@Test func clipImageSearchSingleMixedChineseEnglishTallRebuildAndDeletionBenchmark() async throws {
  let startMem = currentResidentMemoryMB()
  var peakMem = startMem

  // 1. Single image mixed Chinese & English recognition + snippet + search hit & zero false positives
  let singlePNG = renderTextImage(lines: ["发票编号 INV-2026-8841", "七巧本地检索验证 QiqiaoOCR"])
  let singleClip = try makeImageClip(singlePNG)
  let index = ClipImageTextIndex()
  let search = ClipSearch()

  let t0 = ContinuousClock.now
  let map1 = await index.sync(entries: [singleClip]) { _ in }
  let singleElapsed = t0.duration(to: .now)
  peakMem = max(peakMem, currentResidentMemoryMB())

  let singleText = try #require(map1[singleClip.id])
  #expect(singleText.localizedCaseInsensitiveContains("INV-2026-8841") || singleText.contains("8841"))
  #expect(singleText.contains("七巧"))
  let excerpt = ClipImageTextSnippet.excerpt(in: singleText, query: "8841")
  #expect(excerpt != nil)

  await search.updateImageTexts(map1, generation: 1)
  let hitReq = ClipRequest(generation: 1, text: "8841")
  let hitPage = try #require(await search.page(hitReq, entries: [singleClip]))
  #expect(Array(hitPage.rows(for: hitReq, entries: [singleClip])).map(\.id) == [singleClip.id])

  // False positive check
  let missReq = ClipRequest(generation: 1, text: "不存在的随机词ZXQ991")
  let missPage = try #require(await search.page(missReq, entries: [singleClip]))
  #expect(Array(missPage.rows(for: missReq, entries: [singleClip])).isEmpty)

  // 2. Tall image (3600px) top, middle, bottom text recall via tile slicing
  let tallPNG = renderTextImage(
    lines: ["顶部标记 TOP-ALPHA-101", "", "", "中部标记 MID-BETA-202", "", "", "底部标记 BOT-GAMMA-303"],
    width: 800, height: 3600, fontSize: 40
  )
  let tallClip = try makeImageClip(tallPNG)
  let tTall = ContinuousClock.now
  let tallMap = await index.sync(entries: [singleClip, tallClip]) { _ in }
  let tallElapsed = tTall.duration(to: .now)
  peakMem = max(peakMem, currentResidentMemoryMB())

  let tallText = try #require(tallMap[tallClip.id])
  #expect(tallText.contains("101") && tallText.contains("202") && tallText.contains("303"))

  // 3. Burst of 20 images benchmark
  var burstClips: [Clip] = []
  for i in 1...20 {
    let png = renderTextImage(lines: ["批次样本 BATCH-\(String(format: "%02d", i))", "项目编号 QIQIAO-\(1000 + i)"])
    burstClips.append(try makeImageClip(png))
  }
  let tBurst = ContinuousClock.now
  let burstIndex = ClipImageTextIndex()
  let burstMap = await burstIndex.sync(entries: burstClips) { _ in }
  let burstElapsed = tBurst.duration(to: .now)
  peakMem = max(peakMem, currentResidentMemoryMB())

  var hits = 0
  for (i, clip) in burstClips.enumerated() {
    let key = "\(1001 + i)"
    if burstMap[clip.id]?.contains(key) == true { hits += 1 }
  }
  #expect(hits >= 18) // >= 90% recall on synthetic 20-image burst

  // 4. Breakpoint rebuild (reset and rebuild restores index)
  await burstIndex.reset()
  #expect(await burstIndex.snapshot().isEmpty)
  let rebuilt = await burstIndex.sync(entries: Array(burstClips.prefix(5)), forceRebuild: true) { _ in }
  #expect(rebuilt.count == 5)

  // 5. Deletion & expiry leave zero residual in index and search
  let remaining = Array(burstClips.prefix(2))
  let pruned = await burstIndex.prune(keeping: Set(remaining.map(\.id)))
  #expect(pruned.count == 2)
  await search.updateImageTexts(pruned, generation: 2)
  await search.invalidate(before: 2)
  let deletedReq = ClipRequest(generation: 2, text: "1005")
  let deletedPage = try #require(await search.page(deletedReq, entries: remaining))
  #expect(Array(deletedPage.rows(for: deletedReq, entries: remaining)).isEmpty)

  // Clear all -> 0 residual
  let emptyMap = await burstIndex.prune(keeping: [])
  #expect(emptyMap.isEmpty)

  print(String(
    format: "[F2 Benchmark] single=%.2fs tall(3600px)=%.2fs burst20=%.2fs recall=%d/20 startMem=%.1fMB peakMem=%.1fMB",
    Double(singleElapsed.components.seconds) + Double(singleElapsed.components.attoseconds) / 1e18,
    Double(tallElapsed.components.seconds) + Double(tallElapsed.components.attoseconds) / 1e18,
    Double(burstElapsed.components.seconds) + Double(burstElapsed.components.attoseconds) / 1e18,
    hits, startMem, peakMem
  ))
}

@Test func overlappingOCRTilesOwnEachLineExactlyOnce() {
  let upper = ClipImageTextIndex.tileRows(y: 0, height: 1800, total: 3000, overlap: 140)
  let lower = ClipImageTextIndex.tileRows(y: 1660, height: 1340, total: 3000, overlap: 140)
  for y in 1660..<1800 {
    #expect(upper.contains(Double(y) / 1800) != lower.contains(Double(y - 1660) / 1340))
  }
  #expect(upper.contains(0) && lower.contains(0.99))
}

@Test func historyTilesMatchImageIOIncludingTransparencyAndPartialLastWindow() throws {
  let width = 17, stride = width * 4
  let color = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  func raster(_ image: CGImage) throws -> Data {
    let c = try #require(CGContext(data: nil, width: width, height: image.height, bitsPerComponent: 8,
      bytesPerRow: stride, space: color, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    c.setBlendMode(.copy)
    c.interpolationQuality = .none
    c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
    return Data(bytes: try #require(c.data), count: stride * image.height)
  }
  // The next window is only needed when there is at least one new row.
  for height in [2239, 2240, 2241] {
    let writer = try PNGScanlines(width: width, height: height)
    var samples = Data(count: height * stride)
    for i in samples.indices {
      samples[i] = UInt8(truncatingIfNeeded: i * 17 + i / stride)
    }
    try samples.withUnsafeBytes { try writer.append($0, rowBytes: stride, rows: height, premultiplied: false) }
    let png = try writer.finish()
    let file = try #require(CGImageSourceCreateWithData(png as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(file, 0, nil))
    // A clipboard part can be a view into a larger allocation.
    let padded = Data(repeating: 42, count: 11) + png
    let source = try #require(try PNGStripSource(bytes: padded.dropFirst(11)))
    var windows: [Int] = []
    try ClipImageTextIndex.forEachTile(source) { tile, top in
      windows.append(top)
      #expect(tile.width == width && tile.height == min(1200, height - top))
      let box = CGRect(x: 0, y: top, width: width, height: tile.height)
      let reference = try #require(image.cropping(to: box))
      #expect(try raster(tile) == raster(reference))
    }
    #expect(windows == (height > 2240 ? [0, 1040, 2080] : [0, 1040]))
    // A dimension-only EXIF before IDAT is common on the macOS pasteboard.
    // OCR can stream it without teaching file promises to trust this header.
    let prefix = PNGScanlines.header(width: width, height: height)
    let exif = Data([77,77,0,42,0,0,0,8,0,1,135,105,0,4,0,0,0,1,0,0,0,26,0,0,0,0,
                     0,2,160,2,0,4,0,0,0,1,0,0,0,UInt8(width),
                     160,3,0,4,0,0,0,1,0,0,UInt8(height >> 8),UInt8(height & 255),0,0,0,0])
    let system = prefix + PNGScanlines.chunk("eXIf", exif) + png.dropFirst(prefix.count)
    #expect(try PNGStripSource(bytes: system) == nil)
    let streamed = try #require(try PNGStripSource(history: system))
    #expect(throws: PNGStripSource.Failure.unsupported) { try streamed.validatedCapture(system) }
    try ClipImageTextIndex.forEachTile(streamed) { tile, top in
      let box = CGRect(x: 0, y: top, width: width, height: tile.height)
      let reference = try #require(image.cropping(to: box))
      #expect(try raster(tile) == raster(reference))
    }
    var custom = exif
    custom[28] = 1
    let foreign = prefix + PNGScanlines.chunk("eXIf", custom) + png.dropFirst(prefix.count)
    #expect(try PNGStripSource(history: foreign) == nil)
    var broken = system
    broken[prefix.count + 8 + exif.count] ^= 1
    #expect(throws: PNGStripSource.Failure.corrupt) { try PNGStripSource(history: broken) }
    var damaged = png
    damaged[damaged.endIndex - 1] ^= 1
    let bad = try #require(try PNGStripSource(bytes: damaged))
    #expect(throws: PNGStripSource.Failure.corrupt) { try ClipImageTextIndex.forEachTile(bad) { _, _ in } }
  }
}

@Test func historyStripsHonorProfileAndPixelLimits() throws {
  for (width, height) in [(0, 2), (131_073, 1), (10_001, 5_000)] {
    var data = PNGScanlines.header(width: width, height: height)
    data += Data([0, 0, 0, 16]) + Data("IDAT".utf8) + Data(count: 16)
    #expect(try PNGStripSource(bytes: data) == nil)
  }
}

@Test func cancellingImageReadsReleasesSubscribersBeforeVisionReturns() async {
  let queue = DispatchQueue(label: "local.qiqiao.tests.pending-reads")
  let gate = DispatchSemaphore(value: 0)
  let events = AsyncStream<Void>.makeStream()
  let failures = OSAllocatedUnfairLock(initialState: [String]())
  let running = Task {
    await ClipImageReader.ReadRequest(Data([1])).perform(on: queue) { _ in
      events.continuation.yield()
      if gate.wait(timeout: .now() + 5) != .success {
        failures.withLock { $0.append("waited for obsolete recognition") }
      }
      return "旧图"
    }
  }
  var started = events.stream.makeAsyncIterator()
  _ = await started.next()
  let queued = Task {
    await ClipImageReader.ReadRequest(Data([2])).perform(on: queue) { _ in
      failures.withLock { $0.append("recognized a removed image") }
      return "已移除"
    }
  }
  queued.cancel()
  #expect(await queued.value == nil)
  running.cancel()
  #expect(await running.value == nil)
  gate.signal()
  let fresh = await ClipImageReader.ReadRequest(Data([3])).perform(on: queue) { _ in "新图" }
  #expect(fresh == "新图")
  #expect(failures.withLock { $0 }.isEmpty)
}

private actor SyntheticRecognition {
  private var entered: CheckedContinuation<Void, Never>?
  private var held: CheckedContinuation<Void, Never>?
  var isReading: Bool { held != nil }
  private(set) var calls = 0
  func recognize(_ bytes: Data) async -> String? {
    calls += 1
    if bytes.first == 1 {
      await withCheckedContinuation { continuation in
        held = continuation
        entered?.resume()
        entered = nil
      }
    }
    return bytes.first == 1 ? "原图" : "替换图"
  }
  func waitForStart() async {
    if held == nil { await withCheckedContinuation { entered = $0 } }
  }
  func release() { held?.resume(); held = nil }
}

@MainActor @Test func cancelledIndexBatchReleasesRemovedImagesWhileSharedReadContinues() async {
  let backend = SyntheticRecognition()
  let interrupted = OSAllocatedUnfairLock(initialState: false)
  let index = ClipImageTextIndex { data in
    await withTaskCancellationHandler {
      await backend.recognize(data)
    } onCancel: {
      interrupted.withLock { $0 = true }
    }
  }
  let live = Clip(parts: [["public.png": Data([1])]], title: "保留", source: "测试", size: 1)
  let obsolete = Clip(parts: [["public.png": Data([2])]], title: "移除", source: "测试", size: 1)
  var updates = 0
  let old = Task { await index.sync(entries: [live, obsolete]) { _ in updates += 1 } }
  await backend.waitForStart()
  old.cancel()
  _ = await index.prune(keeping: [live.id])
  // Avoid hanging the suite if a regression leaves the old batch waiting.
  let deadline = Task {
    do { try await Task.sleep(for: .seconds(5)) } catch { return }
    await backend.release()
  }
  _ = await old.value
  deadline.cancel()
  #expect(await backend.isReading)
  #expect(!interrupted.withLock { $0 })
  #expect(updates == 0)
  await backend.release()
  await index.reset()
}

@MainActor @Test func imageIndexCannotPublishRemovedOrReplacedBytesFromPendingWork() async {
  for replace in [true, false] {
    let backend = SyntheticRecognition()
    let index = ClipImageTextIndex { await backend.recognize($0) }
    let key = NSPasteboard.PasteboardType.png.rawValue
    let source = Clip(parts: [[key: Data([1])]], title: "样本", source: "测试", size: 1)
    let replacement = source.replacing(parts: [[key: Data([2])]], title: source.title, size: source.size)
    var batches: [[UUID: String]] = []
    let old = Task { await index.sync(entries: [source]) { batches.append($0) } }
    await backend.waitForStart()
    let next = replace ? [replacement] : []
    let now = await index.sync(entries: next) { batches.append($0) }
    await backend.release()
    _ = await old.value
    let expected = replace ? [source.id: "替换图"] : [:]
    #expect(now == expected)
    #expect(await index.snapshot() == expected)
    #expect(batches == [expected])
    if replace {
      var pinned = replacement
      pinned.pinned = true
      #expect(await index.read(pinned) == "替换图")
      _ = await index.sync(entries: [pinned]) { _ in }
      #expect(await backend.calls == 2)
    }
  }
}

@MainActor @Test func interruptedImageBatchStillPublishesWhenRemainingImagesHaveNoText() async {
  let backend = SyntheticRecognition()
  let index = ClipImageTextIndex { data in
    if data.first == 0 { return nil }
    return await backend.recognize(data)
  }
  func image(_ value: UInt8) -> Clip {
    Clip(parts: [[NSPasteboard.PasteboardType.png.rawValue: Data([value])]],
      title: "样本", source: "测试", size: 1)
  }
  let first = image(2), held = image(1), blank = image(0)
  let interrupted = Task { await index.sync(entries: [first, held]) { _ in } }
  await backend.waitForStart()
  interrupted.cancel()
  var latest: [UUID: String] = [:]
  let result = await index.sync(entries: [first, blank]) { latest = $0 }
  await backend.release()
  _ = await interrupted.value
  #expect(result == [first.id: "替换图"])
  #expect(latest == result)
  #expect(await backend.calls == 2)
}

@Test func imageTextKeepsQuantitiesAndAmountsWithTheirOwnRows() {
  let values = [["订单", "数量", "金额"], ["A17", "12", "310.20"], ["B22", "1", "9.00"]]
  let blocks = (0..<3).flatMap { column in
    (0..<3).map { row in
      ImageReading.Block(text: values[row][column],
        bounds: CGRect(x: 100 * column + row, y: 100 - 40 * row + column, width: 72, height: 22))
    }
  }
  let expected = "订单\t数量\t金额\nA17\t12\t310.20\nB22\t1\t9.00"
  #expect(ImageReading.tableRows(blocks) == expected)
  #expect(ImageReading.tableRows(blocks.reversed()) == expected)
  #expect(ImageReading.tableRows(Array(blocks.dropLast())) == nil)
  for delta in [CGPoint(x: 65, y: 0), CGPoint(x: -50, y: 0), CGPoint(x: 0, y: -11)] {
    var uncertain = blocks
    uncertain[4] = .init(text: "12", bounds: blocks[4].bounds.offsetBy(dx: delta.x, dy: delta.y))
    #expect(ImageReading.tableRows(uncertain) == nil)
  }
  let article = blocks.map { ImageReading.Block(text: "段落 " + $0.text, bounds: $0.bounds) }
  #expect(ImageReading.tableRows(article) == nil)
  var shiftedHeader = blocks
  shiftedHeader[6] = .init(text: "金额", bounds: blocks[6].bounds.offsetBy(dx: 96, dy: 0))
  #expect(ImageReading.tableRows(shiftedHeader) == nil)
  var lists = [ImageReading.Block]()
  for column in 0..<4 {
    for row in 0..<3 {
      let n = column / 2 * 3 + row + 1
      lists.append(.init(text: column.isMultiple(of: 2) ? "\(n)." : "第 \(n) 条",
                         bounds: CGRect(x: column * 100, y: 100 - row * 40, width: 60, height: 20)))
    }
  }
  #expect(ImageReading.tableRows(lists) == nil)
  for index in stride(from: 0, to: lists.count, by: 3) {
    lists[index] = .init(text: "清单", bounds: lists[index].bounds)
  }
  #expect(ImageReading.tableRows(lists) == nil)
}

@Test func imageTextKeepsParallelDirectoriesInTheirOriginalReadingOrder() {
  let entries = [["序号", "1.", "2."], ["分机", "101", "102"],
                 ["序号", "3.", "4."], ["分机", "103", "104"]]
  func blocks(_ labels: [String], gutter: Int) -> [ImageReading.Block] {
    entries.enumerated().flatMap { column, values in
      values.enumerated().map { row, value in
        let x = column * 100 + (column >= 2 ? gutter : 0)
        return ImageReading.Block(text: row == 0 ? labels[column] : value,
          bounds: CGRect(x: x, y: 100 - row * 40, width: 60, height: 20))
      }
    }
  }
  #expect(ImageReading.tableRows(blocks(["序号", "分机", "序号", "分机"], gutter: 0)) == nil)
  #expect(ImageReading.tableRows(blocks(["No.", "Ext", "ＮＯ", "EXT."], gutter: 0)) == nil)
  #expect(ImageReading.tableRows(blocks(["序号", "一部分机", "编号", "二部分机"], gutter: 240)) == nil)
  #expect(ImageReading.tableRows(blocks(["编号", "总计", "在岗", "缺勤"], gutter: 0)) != nil)
}

@Test func imageTextDoesNotCorrectDigitsBetweenDifferentRowsOrColumns() {
  let original = ["438297", "1234", "2345", "3456"].enumerated().map { i, text in
    ImageReading.Block(text: text, bounds: CGRect(x: (i % 2) * 100, y: (i / 2) * 50, width: 80, height: 25))
  }
  let scale = CGAffineTransform(scaleX: 0.5, y: 0.5)
  var sample = original.map { ImageReading.Block(text: $0.text, bounds: $0.bounds.applying(scale)) }
  sample[0] = .init(text: "438291", bounds: sample[0].bounds)
  #expect(ImageReading.sameLines(original, sample, transform: scale))
  sample.swapAt(1, 3)
  #expect(!ImageReading.sameLines(original, sample, transform: scale))
  sample.swapAt(1, 3)
  sample.swapAt(2, 3)
  #expect(!ImageReading.sameLines(original, sample, transform: scale))
}

// Reproduce the larger F2 experiment separately from the 20-image smoke
// benchmark. Queries and expected lines are fixed before running Vision.
// Uses the test host's in-process recognizer and only a named pasteboard.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["QQ_IMAGE_CORPUS"] == "1"))
func mixedImageSearchCorpus() async throws {
  _ = NSApplication.shared
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: folder) }
  let groups = ["聊天", "表格", "报错", "订单", "低清"]
  let words = ["松风", "潮声", "晨光", "清泉", "夏雨", "星河", "新月", "山林", "花园", "冬雪"]
  let code = ["CHAT", "PART", "ERR", "ORDER", "NOTE"]
  let negatives = (0..<20).map { "771950" + String(20 + $0) }
  let excluded = (0..<20).map { "887630" + String(30 + $0) }
  struct Target {
    let clip: Clip
    let lines: [String]
    let query: String
    let amount: String?
  }
  let initial = currentResidentMemoryMB()
  var fixtures = [[Target]]()
  for g in groups.indices {
    var group = [Target]()
    for i in 0..<40 {
      let ref = String(42800618 + g * 101087 + i * 23)
      let amount = String(format: "%d.%02d", 210 + i * 31, (7 * i + 9) % 100)
      let token: String = switch i % 4 {
      case 0: words[i / 4] + groups[g]
      case 1: ref
      case 2: code[g] + String(ref.suffix(5))
      default: groups[g] + String(ref.suffix(5))
      }
      let lines: [String] = switch g {
      case 0: ["设计组 Team", "请确认 \(token)", "明天上午开会"]
      case 1: ["编号       数量       金额", "\(token)       12       \(amount)", "仓库 West       16       289.00"]
      case 2: ["Request failed", "错误编号 \(token)", "请检查本机配置"]
      case 3: ["收货清单 Order", "项目 \(token)", "实付 CNY \(amount)"]
      default: ["本周简报 Notes", "计划 \(token)", "下周复核进度"]
      }
      let data = autoreleasepool {
        renderTextImage(lines: lines, width: g == 4 ? 256 : 800, height: g == 4 ? 96 : 240,
                        fontSize: g == 4 ? 12 : 30)
      }
      group.append(Target(clip: try makeImageClip(data), lines: lines, query: token,
                          amount: g == 1 || g == 3 ? amount : nil))
    }
    fixtures.append(group)
  }
  let targets = fixtures.flatMap { Array($0.prefix(20)) }
  let all = fixtures.flatMap { $0 }
  try #require(all.count == 200 && targets.count == 100)
  for target in targets {
    try #require(all.filter { $0.lines.joined(separator: "\n").contains(target.query) }.count == 1)
  }
  var entries = all.map(\.clip)
  let markers = ["ConcealedType", "TransientType", "AutoGeneratedType"]
  for (n, token) in excluded.enumerated() {
    let png = renderTextImage(lines: ["排除样本 \(token)"])
    board.clearContents()
    if n < 15 {
      let item = NSPasteboardItem()
      try #require(item.setData(png, forType: .png))
      try #require(item.setString("1", forType: .init("org.nspasteboard." + markers[n % 3])))
      try #require(board.writeObjects([item]))
      #expect(Clip.read(board, source: "隔离样本", scope: .skipMarked) == nil)
    } else {
      // A file reference is searchable by its name. Never open its pixels.
      let file = folder.appendingPathComponent("sample-\(n).png")
      try png.write(to: file)
      try #require(board.writeObjects([file as NSURL]))
      let link = try #require(Clip.read(board, source: "隔离样本", scope: .skipMarked))
      #expect(ClipImageTextIndex.imageData(for: link) == nil)
      entries.append(link)
    }
  }
  for i in entries.count..<10_000 {
    let text = "日常记录 \(i) 会议和图表备注"
    entries.append(Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)]],
                        title: text, source: "隔离", size: text.utf8.count))
  }
  // Spread records across the full index, using the same order on every run.
  entries = (0..<10_000).map { entries[$0 * 7919 % 10_000] }
  let index = ClipImageTextIndex(), search = ClipSearch()
  let started = ContinuousClock.now
  let map = await index.sync(entries: entries) { _ in }
  let indexed = ContinuousClock.now
  await search.updateImageTexts(map, generation: 1)
  func hits(_ query: String) async throws -> [UUID] {
    let request = ClipRequest(generation: 1, text: query)
    guard let page = await search.page(request, entries: entries) else { throw CancellationError() }
    return page.rows(for: request, entries: entries).prefix(5).map(\.id)
  }
  var found = 0, exact = 0, amounts = 0, absent = 0, forbidden = 0, identifiers = 0
  func withoutSpaces(_ text: String) -> String {
    text.filter { !$0.isWhitespace }
  }
  for g in groups.indices {
    let coverage = fixtures[g].filter { map[$0.clip.id] != nil }.count
    var top = 0, correct = 0, amountHits = 0, identifierHits = 0
    var spacingOnly = 0, reflowed = 0, reordered = 0, changed = 0
    for target in fixtures[g].prefix(20) {
      if try await hits(target.query).contains(target.clip.id) { top += 1 }
      guard let text = map[target.clip.id] else { continue }
      try #require(Clip.writePlain(text, to: board) != nil)
      let copy = try #require(board.string(forType: .string))
      let expected = target.lines.joined(separator: "\n")
      if groups[g] == "表格" {
        // Preserve cell boundaries. Concatenating cells would equate A17 | 12 with A171 | 2.
        let rows = copy.components(separatedBy: "\n").map { $0.components(separatedBy: "\t") }
        let amount = try #require(target.amount)
        #expect(rows == [["编号", "数量", "金额"], [target.query, "12", amount], ["仓库 West", "16", "289.00"]])
      }
      if copy == expected { correct += 1 }
      else if copy.components(separatedBy: "\n").map(withoutSpaces) == target.lines.map(withoutSpaces) {
        spacingOnly += 1
      } else if withoutSpaces(copy) == withoutSpaces(expected) {
        reflowed += 1
      } else if withoutSpaces(copy).sorted() == withoutSpaces(expected).sorted() {
        reordered += 1
      } else {
        changed += 1
      }
      if copy.contains(target.query) { identifierHits += 1 }
      if let amount = target.amount, copy.contains(amount) { amountHits += 1 }
    }
    found += top
    if groups[g] == "表格" { #expect(correct + spacingOnly == 20 && amountHits == 20) }
    exact += correct
    amounts += amountHits
    identifiers += identifierHits
    print("F2GROUP \(groups[g]) indexed=\(coverage)/40 top5=\(top)/20 fullText=\(correct)/20 tokens=\(identifierHits)/20")
    print("F2TEXT \(groups[g]) exact=\(correct) spacingOnly=\(spacingOnly) reflowed=\(reflowed) reordered=\(reordered) changed=\(changed) missing=\(20 - correct - spacingOnly - reflowed - reordered - changed)")
  }
  for query in negatives where try await !hits(query).isEmpty { absent += 1 }
  for query in excluded where try await !hits(query).isEmpty { forbidden += 1 }
  let finish = ContinuousClock.now
  var usage = rusage_info_v4()
  let measured = withUnsafeMutablePointer(to: &usage) {
    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
  }
  try #require(measured == 0)
  print("F2CORPUS history=\(entries.count) indexed=\(map.count)/200 top5=\(found)/100 falsePositives=\(absent)/20 excluded=\(forbidden)/20 exact=\(exact)/100 tokens=\(identifiers)/100 amounts=\(amounts)/40")
  print("F2COST indexing=\(started.duration(to: indexed)) searchAndCopy=\(indexed.duration(to: finish)) initialRSSMiB=\(initial) peakPhysBytes=\(usage.ri_lifetime_max_phys_footprint)")
  #expect(found >= 90)
  #expect(absent == 0)
  #expect(forbidden == 0)
  await index.reset()
  #expect(await index.snapshot().isEmpty)
}
