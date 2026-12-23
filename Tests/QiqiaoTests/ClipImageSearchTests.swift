import AppKit
import Darwin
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

private actor SyntheticRecognition {
  private var entered: CheckedContinuation<Void, Never>?
  private var held: CheckedContinuation<Void, Never>?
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
