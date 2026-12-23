import AppKit
import Testing
@testable import Qiqiao

// Opt-in, synthetic data only. Run the same file against both builds with
// QQ_INTERACTION_BENCH=1 swift test -c release --no-parallel --filter interactionBenchmark
private struct Latencies {
  var samples = [Double]()
  mutating func record(_ start: ContinuousClock.Instant) {
    let delta = start.duration(to: .now).components
    samples.append(Double(delta.seconds) * 1_000 + Double(delta.attoseconds) * 1e-15)
  }
  func report(_ name: String) {
    let times = samples.sorted()
    func percentile(_ p: Int) -> Double { times[(times.count * p + 99) / 100 - 1] }
    let values = [percentile(50), percentile(95), percentile(100)].map { String(format: "%.5f", $0) }
    print("QQBENCH \(name) n=\(times.count) p50/p95/max-ms=\(values.joined(separator: "/"))")
  }
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["QQ_INTERACTION_BENCH"] == "1"))
func interactionBenchmarkSearch() async throws {
  var timings = Latencies()
  let queries = ["截图", "截图 延时", "pmqs", "文件", "p d f", "历史", "菜单栏", "不休眠", "长图", "侧键"]
  var total = 0
  for i in 0..<500 {
    let start = ContinuousClock.now
    let result = Feature.search(queries[i % queries.count])
    timings.record(start)
    total += result.count
  }
  timings.report("feature.typing")
  #expect(total > 0)
  let keys = Shortcut(reserved: { [] }, registerQuickKey: { _, _, _ in {} })
  defer { keys.stop() }
  try #require(keys.bind(.pasteList, .pasteMigration, persist: false) == nil)
  let lookups = queries + ["⇧⌘V", "cmd + shift + v", "⌥ Tab", "窗口太多"]
  timings = Latencies()
  var matched = 0
  for i in 0..<700 {
    let start = ContinuousClock.now
    let result = Feature.search(lookups[i % lookups.count], shortcuts: keys)
    timings.record(start)
    if result.first?.binding != nil { matched += 1 }
  }
  timings.report("feature.typingWithBindings")
  #expect(matched == 150)
  timings = Latencies()
  let windows = (0..<120).map { i in
    Target(pid: pid_t(i % 5 + 1), name: "文稿 \(i % 5)", detail: "第\(i)期会议纪要与项目复盘", appOnly: false)
  }
  var list = CycleList()
  list.freeze(windows, order: [])
  let search = ["x", "xm", "xmf", "xmfp", "xm", "会议", "文稿 会议", ""]
  for i in 0..<160 {
    let start = ContinuousClock.now
    list.replaceQuery(search[i % search.count])
    timings.record(start)
    #expect(list.rows.count == windows.count)
  }
  timings.report("windows.typing120")
  func entry(_ i: Int) -> Clip {
    let title = "第\(i)份工作记录季度汇总"
    let data = Data(title.utf8)
    return Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: data]],
                title: title, source: "示例", size: data.count, pinned: i.isMultiple(of: 12))
  }
  var entries = (0..<10_000).map(entry)
  let index = ClipSearch()
  timings = Latencies()
  for _ in 0..<120 {
    let start = ContinuousClock.now
    let page = await index.page(ClipRequest(generation: 1, text: ""), entries: entries)
    timings.record(start)
    #expect(page?.offsets.count == entries.count && page?.removable == 9166)
  }
  timings.report("history.open10000")
  timings = Latencies()
  for generation in 1...6 {
    if generation > 1 {
      entries.removeLast()
      entries.insert(entry(10_000 + generation), at: 0)
    }
    let start = ContinuousClock.now
    await index.invalidate(before: generation, keeping: entries)
    let page = await index.page(ClipRequest(generation: generation, text: "8961份"), entries: entries)
    timings.record(start)
    #expect(page?.offsets == [8960 + generation])
    if generation == 1 {
      timings.report("history.cold10000")
      timings = Latencies()
    }
  }
  timings.report("history.afterCopy10000")
  timings = Latencies()
  for i in 0..<120 {
    let start = ContinuousClock.now
    let page = await index.page(ClipRequest(generation: 6, text: "\(i + 7300)份"), entries: entries)
    timings.record(start)
    #expect(page?.offsets == [i + 7305])
  }
  timings.report("history.find10000")
  #expect(await index.page(ClipRequest(generation: 6, text: "gzjl"), entries: entries)?.offsets.count == 10_000)
}

// End-to-end through Model.history (including capacity enforcement and actor
// hand-off), without overriding the invalidation policy of either version.
// Set QQ_INTERACTION_ROUNDS=20 for 20 cold indexes and 100 live copies.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["QQ_INTERACTION_BENCH"] == "1"))
func interactionBenchmarkHistoryLifecycle() async throws {
  func text(_ value: String, source: String) -> Clip {
    let bytes = Data(value.utf8)
    return Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: bytes]], title: value,
                source: source, size: bytes.count)
  }
  func entry(_ i: Int) -> Clip { text("第\(i)份工作记录季度汇总", source: "示例") }
  let corpus = (0..<10_000).map(entry)
  let mixed = (0..<10_000).map { i -> Clip in
    let body = Data("任务 #\(i) 设计讨论".utf8)
    switch i % 5 {
    case 0: return text("项目记录 \(i) report", source: "Notes")
    case 1: return text("Résumé \(i) progress", source: "Mail")
    case 2: return Clip(parts: [["public.file-url": Data("file:///tmp/%E6%B5%8B%E8%AF%95\(i).pdf".utf8)]],
                        title: "文件 \(i)", source: "Finder", size: 45)
    case 3: return Clip(parts: [["public.utf8-plain-text": body], ["public.url": Data("https://example.invalid".utf8)]],
                        title: "多项", source: "文稿", size: body.count + 23)
    default: return text("第\(i)期会议纪要与项目复盘", source: "示例")
    }
  }
  let count = min(100, max(1, Int(ProcessInfo.processInfo.environment["QQ_INTERACTION_ROUNDS"] ?? "") ?? 1))
  var cold = Latencies(), after = Latencies(), pinyin = Latencies(), mixedCold = Latencies()
  var mixedPinyin = Latencies(), pinyinFirst = Latencies()
  func find(_ query: String, in model: Model, timing: inout Latencies) async throws -> [Int] {
    let start = ContinuousClock.now
    let request = ClipRequest(generation: model.historyGeneration, text: query)
    let result = await model.historyPage(request)
    timing.record(start)
    return try #require(result).offsets
  }
  for _ in 0..<count {
    let model = Model()
    model.history = History(entries: corpus)
    #expect(try await find("8961份", in: model, timing: &cold) == [8961])
    for i in 0..<5 {
      let next = entry(10_000 + i)
      let start = ContinuousClock.now
      let inserted = model.history.add(next)
      let request = ClipRequest(generation: model.historyGeneration, text: "8961份")
      let result = await model.historyPage(request)
      after.record(start)
      #expect(inserted && result?.offsets == [8962 + i] && model.history.entries.count == 10000)
    }
    #expect(try await find("gzjl", in: model, timing: &pinyin).count == 10_000)
    let files = Model()
    files.history = History(entries: mixed)
    #expect(try await find("测试", in: files, timing: &mixedCold).count == 2_000)
    #expect(try await find("xmfp", in: files, timing: &mixedPinyin).count == 2_000)
    let letters = Model()
    letters.history = History(entries: corpus)
    #expect(try await find("gzjl", in: letters, timing: &pinyinFirst).count == 10_000)
    await model.clipSearch.discardIndex()
    await files.clipSearch.discardIndex()
    await letters.clipSearch.discardIndex()
  }
  cold.report("model.chineseCold10000")
  after.report("model.addThenSearch10000")
  pinyin.report("model.pinyinAfterChinese10000")
  mixedCold.report("model.mixedChineseCold10000")
  mixedPinyin.report("model.mixedPinyinAfterChinese10000")
  pinyinFirst.report("model.pinyinCold10000")
}

// No digits or repeated titles. The first match time and final count measure
// different things, especially on a cold dictionary of dissimilar phrases.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["QQ_INTERACTION_BENCH"] == "1"))
func interactionBenchmarkVariedHistory() async throws {
  let places = "南昌 厦门 北京 上海 广州 深圳 西安 成都 宁波 杭州 南京 天津 苏州 重庆 大连 济南 青岛 哈尔滨 长春 福州 长沙 武汉 郑州 沈阳 佛山".split(separator: " ")
  let topics = "用户反馈 客户回访 培训计划 办公电脑 招标流程 场地维护 开幕演讲 线路变更 发票处理 远程会议 项目进度 财务审批 合同条款 工位调整 图文排版 银行流水 人员调整 进场登记 流程说明 需求变更".split(separator: " ")
  let objects = "文档 表格 草图 资料 公告 预算 合同 文件 示例 说明 模板 流程 地图 回执 报价 照片 方案 排班 记录 原件".split(separator: " ")
  var clips: [Clip] = []
  for object in objects {
    for topic in topics {
      for place in places {
        let title = "\(place)团队确认\(topic)以后给我一份\(object)"
        let data = Data(title.utf8)
        clips.append(Clip(parts: [["public.utf8-plain-text": data]], title: title, source: "示例", size: data.count))
      }
    }
  }
  try #require(Set(clips.map(\.title)).count == 10_000)
  let count = min(20, max(1, Int(ProcessInfo.processInfo.environment["QQ_INTERACTION_ROUNDS"] ?? "") ?? 1))
  var chinese = Latencies(), first = Latencies(), all = Latencies()
  for _ in 0..<count {
    let model = Model()
    model.history.entries = clips
    let generation = model.historyGeneration
    let start = ContinuousClock.now
    let bank = await model.historyPage(ClipRequest(generation: generation, text: "银行"))
    chinese.record(start)
    #expect(bank?.offsets.count == 500)
    var leading: [Int]?
    let began = ContinuousClock.now
    let result = await model.historyPage(ClipRequest(generation: generation, text: "tdqr")) { page in
      first.record(began)
      leading = page.offsets
    }
    if leading == nil { first.record(began) }
    all.record(began)
    let page = try #require(result)
    #expect(page.offsets.count == 10_000 && page.offsets.starts(with: leading ?? []))
    await model.clipSearch.discardIndex()
  }
  chinese.report("model.variedChineseCold10000")
  first.report("model.variedPinyinFirstMatches10000")
  all.report("model.variedPinyinAll10000")
}
