import Foundation
import Testing

@testable import Qiqiao

extension ClipSearch {
  func find(_ text: String, entries: [Clip], generation: Int) async -> Set<UUID> {
    let request = ClipRequest(generation: generation, text: text)
    guard let page = await page(request, entries: entries) else { return [] }
    return Set(page.rows(for: request, entries: entries).map(\.id))
  }
}

private func searchClip(_ title: String, _ source: String = "测试", body: String? = nil) -> Clip {
  let data = Data((body ?? title).utf8)
  return Clip(
    parts: [["public.utf8-plain-text": data]], title: title, source: source, size: data.count)
}

@Test func searchChanges() async {
  let index = ClipSearch()
  let a = searchClip("七巧工具", "备忘录")
  let b = searchClip("Café", body: String(repeating: "X", count: 5000) + "尾部")
  for query in ["七巧", "qiqiao", "qqgj", "bwl", "BEIWANG"] {
    #expect(await index.find(query, entries: [a, b], generation: 0) == [a.id])
  }
  for query in ["CAFE", "尾部"] {
    #expect(await index.find(query, entries: [a, b], generation: 0) == [b.id])
  }
  var history = History(entries: [a, b])
  _ = history.add(searchClip("七巧工具", "新来源"))
  #expect(await index.find("xly", entries: history.entries, generation: 1) == [a.id])
  #expect(await index.find("bwl", entries: history.entries, generation: 1).isEmpty)
  #expect(await index.find("qq", entries: [], generation: 2).isEmpty)
}

private func reportSearch(_ name: String, _ times: [Duration]) {
  let sorted = times.sorted()
  guard sorted.count == 100 else {
    Issue.record("Incomplete sample set")
    return
  }
  let exceeded = sorted.filter { $0 > .milliseconds(30) }.count
  print(name, "n=100 p50", sorted[49], "p95", sorted[94], "max", sorted[99], "over30ms", exceeded)
}

@Test func tenThousandQueries() async {
  let entries = (0..<10000).map { searchClip("项目记录 \($0) report", "Notes") }
  let index = ClipSearch()
  let start = ContinuousClock.now
  await index.prepare(entries, generation: 1)
  print("QQINDEX cold", start.duration(to: .now))
  var times: [Duration] = []
  for i in 0..<100 {
    let query = [
      "项目", "xmjl", "report", "不存在", "记录 9999", "xiangmu", "Notes", "ＸＭＪＬ", "REPORT", "00000",
    ][i % 10]
    let expected = [10000, 10000, 10000, 0, 1, 10000, 10000, 10000, 10000, 0][i % 10]
    let tick = ContinuousClock.now
    let ids = await index.find(query, entries: entries, generation: 1)
    times.append(tick.duration(to: .now))
    #expect(ids.count == expected, "query \(query) found \(ids.count)")
  }
  reportSearch("QQINDEX", times)
}

@Test func mixedSearch() async {
  let index = ClipSearch()
  let entries = (0..<10_000).map { i -> Clip in
    switch i % 5 {
    case 0: return searchClip("设计稿 \(i)", "示例")
    case 1:
      return Clip(
        parts: [["public.file-url": Data("file:///tmp/%E6%B5%8B%E8%AF%95\(i).pdf".utf8)]],
        title: "文件 \(i)", source: "Finder", size: 40)
    case 2:
      return Clip(
        parts: [["public.png": Data(repeating: 1, count: 256)]], title: "图片 \(i)",
        source: "Preview", size: 256)
    case 3:
      return Clip(
        parts: [
          ["public.utf8-plain-text": Data("hello".utf8)],
          ["public.utf8-plain-text": Data("第二项 \(i)".utf8)],
        ], title: "多项", source: "TextEdit", size: 30)
    default: return searchClip("重复文本", "Notes")
    }
  }
  let start = ContinuousClock.now
  await index.prepare(entries, generation: 4)
  print("QQMIXED cold", start.duration(to: .now))
  var times: [Duration] = []
  for i in 0..<100 {
    let query = ["sjg", "测试", "tupian", "dex", "重复文本"][i % 5]
    let tick = ContinuousClock.now
    let ids = await index.find(query, entries: entries, generation: 4)
    times.append(tick.duration(to: .now))
    let expected = Set(stride(from: i % 5, to: entries.count, by: 5).map { entries[$0].id })
    let exact = ids == expected
    #expect(exact, "\(query) returned \(ids.count)")
  }
  reportSearch("QQMIXED", times)
  await index.prepare([], generation: 5)
  #expect(await index.find("hello", entries: entries, generation: 4).isEmpty)
}

@Test func historyPanelWorkload() async {
  var entries = (0..<10000).map { searchClip("项目记录 \($0) report", "Notes") }
  for i in stride(from: 0, to: entries.count, by: 10) { entries[i].pinned = true }
  let index = ClipSearch()
  await index.prepare(entries, generation: 1)
  let now = Date()
  var times: [Duration] = []
  for i in 0..<100 {
    let text = ["", "xmjl", "REPORT", "项目", "不存在"][i % 5]
    let criteria = ClipFilter(age: i % 2 == 0 ? .week : .all)
    let tick = ContinuousClock.now
    let request = ClipRequest(generation: 1, text: text, criteria: criteria, now: now)
    guard let result = await index.page(request, entries: entries) else {
      Issue.record("missing results")
      return
    }
    let rows = result.rows(for: request, entries: entries)
    let sources = result.sources
    let removable = result.removable
    times.append(tick.duration(to: .now))
    #expect(sources == ["Notes"])
    #expect(removable == (text == "不存在" ? 0 : 9000))
    #expect(rows.count == (text == "不存在" ? 0 : 10000))
    if !rows.isEmpty {
      #expect(rows[999].id == entries[9990].id && rows[1000].id == entries[1].id)
    }
  }
  reportSearch("QQPANEL", times)
}

@Test func staleAndCancelledPagesDoNotExposeNewHistory() async throws {
  let index = ClipSearch()
  let entries = [searchClip("旧记录"), searchClip("新记录")]
  let request = ClipRequest(generation: 1, text: "新")
  let found = await index.page(request, entries: entries)
  let page = try #require(found)
  #expect(page.rows(for: request, entries: entries).first?.id == entries[1].id)
  let next = ClipRequest(generation: 2, text: "新")
  #expect(page.rows(for: next, entries: []).isEmpty)
  #expect(page.rows(for: ClipRequest(generation: 1, text: "旧"), entries: entries).isEmpty)
  #expect(
    page.rows(
      for: ClipRequest(generation: 1, text: "新", criteria: ClipFilter(pinned: true)),
      entries: entries
    ).isEmpty)
  await index.prepare([], generation: 2)
  #expect(await index.page(request, entries: entries) == nil)
  let cancelled = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return await index.page(ClipRequest(generation: 3, text: ""), entries: entries)
  }
  #expect(await cancelled.value == nil)
}

@Test func rapidRequestsPreserveExactRowsAndOrder() async {
  let index = ClipSearch()
  var entries = (0..<180).map { searchClip("设计讨论 \($0)", $0 % 2 == 0 ? "文档" : "浏览器") }
  for i in stride(from: 0, to: entries.count, by: 3) { entries[i].pinned = true }
  let batch = entries
  await index.prepare(batch, generation: 1)
  await withTaskGroup(of: Bool.self) { group in
    for i in 0..<100 {
      let text = ["sjtl", "shejitaolun", "设计", "未命中"][i % 4]
      let criteria = ClipFilter(pinned: i % 3 == 0, source: i % 5 == 0 ? "文档" : nil)
      let request = ClipRequest(generation: 1, text: text, criteria: criteria)
      group.addTask {
        guard let page = await index.page(request, entries: batch) else { return false }
        let expected = batch.filter { item in
          text != "未命中" && (!criteria.pinned || item.pinned)
            && (criteria.source == nil || item.source == criteria.source)
        }.sorted { $0.pinned && !$1.pinned }
        return page.rows(for: request, entries: batch).map(\.id) == expected.map(\.id)
          && page.removable == expected.filter { !$0.pinned }.count && page.sources.count == 2
      }
    }
    for await correct in group { #expect(correct) }
  }
}

@Test func orderedSearchTracksRepinsReorderingAndEviction() async throws {
  let index = ClipSearch()
  var entries = [
    searchClip("Café", "旧来源"), searchClip("cafe", "其他"),
    searchClip("无关", "长文", body: String(repeating: "汉", count: 4200) + "尾部"),
  ]
  let first = ClipRequest(generation: 1, text: "ＣＡＦＥ")
  let initial = await index.page(first, entries: entries)
  #expect(initial?.offsets == [0, 1])
  entries.swapAt(0, 2)
  entries[2].pinned = true
  let second = ClipRequest(generation: 2, text: "cafe")
  let pinned = await index.page(second, entries: entries)
  #expect(pinned?.offsets == [2, 1] && pinned?.removable == 1)
  #expect(
    await index.page(ClipRequest(generation: 2, text: "尾部"), entries: entries)?.offsets == [0])
  entries.removeLast()
  let third = ClipRequest(generation: 3, text: "cafe")
  let pruned = await index.page(third, entries: entries)
  #expect(pruned?.offsets == [1])
  #expect(pruned?.sources == ["其他", "长文"].sorted())
  #expect(await index.page(second, entries: entries) == nil)
}

@Test func longBodiesMatchShortFieldSemantics() async {
  let index = ClipSearch()
  let a = searchClip("摘要", body: String(repeating: "Z", count: 5000) + "Ｃａｆé")
  let url = "file:///tmp/" + String(repeating: "p", count: 5000) + "/%E4%B8%83%E5%B7%A7.pdf"
  let b = Clip(
    parts: [["public.file-url": Data(url.utf8)]], title: "文件", source: "Files", size: url.utf8.count
  )
  let c = searchClip("other", body: String(repeating: "-", count: 4096) + "tail")
  let items = [a, b, c]
  #expect(await index.find("cafe", entries: items, generation: 1) == [a.id])
  #expect(await index.find("七巧.pdf", entries: items, generation: 1) == [b.id])
  #expect(await index.find("-tail", entries: items, generation: 1) == [c.id])
  #expect(await index.find("ＴＡＩＬ", entries: items, generation: 1) == [c.id])
}

@Test func longFieldCandidatesRequireExactMatches() async {
  let index = ClipSearch()
  let repeated = String(repeating: "ＱＩＱＩＡＯ: ", count: 500)
  let varied = (0..<1500).map { String($0 * 7187, radix: 32, uppercase: true) }.joined(
    separator: "/")
  let left = String(repeating: "a", count: 125) + "abc"
  let right = "def" + String(repeating: "b", count: 125)
  let bodies = [
    left + repeated + "mIdDLÉ 中间" + repeated + right,
    left + varied + "mIdDLÉ 中间" + varied + right,
    left + String(repeating: "xyz", count: 3000) + "middle 中间" + right,
    left + repeated + "abcdef" + repeated + right,
    "x" + varied + "abc---bcd---cde---def" + varied + "!",
    left + varied + "变化 AbCdEfGh ZZ" + varied + right,
  ]
  let items = bodies.enumerated().map { searchClip("note\($0.offset)", "app", body: $0.element) }
  for term in [
    "!", "f!", "abcdefgh zz", "变化 abc", "abcdef", "ＡＢＣＤＥＦ", "middle 中间", "中间", "qiqiao:", "xyz",
    String(repeating: "a", count: 124) + "abc", String(repeating: "b", count: 126),
    "q" + String(repeating: "z", count: 200),
  ] {
    let options: String.CompareOptions = [
      .caseInsensitive, .widthInsensitive, .diacriticInsensitive,
    ]
    let locale = Locale(identifier: "zh_CN")
    let expected = bodies.indices.filter {
      bodies[$0].folding(options: options, locale: locale).contains(
        term.folding(options: options, locale: locale))
    }
    let page = await index.page(ClipRequest(generation: 1, text: term), entries: items)
    #expect(page?.offsets == expected)
  }
  let stale = Task { await index.page(ClipRequest(generation: 2, text: "middle"), entries: items) }
  stale.cancel()
  _ = await stale.value
  #expect(
    await index.page(ClipRequest(generation: 2, text: "middle"), entries: items)?.offsets == [
      0, 1, 2,
    ])
  #expect(await index.page(ClipRequest(generation: 3, text: "middle"), entries: [])?.offsets == [])
  #expect(await index.page(ClipRequest(generation: 2, text: "middle"), entries: items) == nil)
}

@Test func overflowAfterAnotherItemAndShortFileTitle() async {
  let raw = "file:///tmp/%E4%B8%83%E5%B7%A7.pdf"
  let file = Clip(
    parts: [["public.file-url": Data(raw.utf8)]], title: raw, source: "Files", size: raw.utf8.count)
  let value = String(repeating: "b", count: 4096)
  let many = Clip(
    parts: [
      ["public.utf8-plain-text": Data(value.utf8)], ["public.utf8-plain-text": Data("Ｃａｆé".utf8)],
      ["public.utf8-plain-text": Data([0xff, 0xfe])],
    ], title: "多项", source: "Notes", size: 4110)
  let index = ClipSearch()
  let items = [file, many]
  #expect(await index.find("七巧.pdf", entries: items, generation: 1) == [file.id])
  #expect(await index.find("cafe", entries: items, generation: 1) == [many.id])
  #expect(await index.find("bcafe", entries: items, generation: 1).isEmpty)
}

@Test func concurrentColdIndexMatchesFullPhraseTransliteration() async throws {
  let phrases = ["重庆银行", "音乐会", "重新加载", "设计稿", "设计稿-1", "行李", "七巧", "文件名", "测试"]
  let endings = [
    "123.pdf", " 999 REPORT", " ABC123", "  a  b", " C++", " ２号", " ١٢٣", " A\u{301}", " 😀", " 文件",
  ]
  let entries = (0..<2300).map { i in
    searchClip(phrases[i % phrases.count] + endings[i % endings.count], "Preview")
  }
  let index = ClipSearch()
  let queries = [
    "chongqingyinhang999report", "c q", "shejigaoabc123", "chongxin", "sjg9r", "qqab", "测试", "文件名",
    "ＡＢＣ１２３", "xingli", "yinyuehui",
  ]
  let options: String.CompareOptions = [.caseInsensitive, .widthInsensitive, .diacriticInsensitive]
  let locale = Locale(identifier: "zh_CN")
  let expected = entries.map { value in
    let latin = value.title.applyingTransform(.mandarinToLatin, reverse: false) ?? ""
    let words = latin.folding(options: options, locale: locale).split(whereSeparator: {
      $0.isWhitespace
    })
    return [
      value.title.folding(options: options, locale: locale), words.joined(),
      String(words.compactMap(\.first)),
    ]
  }
  await withTaskGroup(of: Bool.self) { group in
    for query in queries {
      group.addTask {
        let page = await index.page(ClipRequest(generation: 8, text: query), entries: entries)
        let key = query.folding(options: options, locale: locale)
        return page?.offsets
          == expected.indices.filter { i in expected[i].contains { $0.contains(key) } }
      }
    }
    for await match in group { #expect(match) }
  }
}

@Test func newerGenerationWinsWhileColdBuildIsPending() async {
  let index = ClipSearch()
  let entries = (0..<5000).map { searchClip("工作日志第\($0)条") }
  let stale = Task { await index.page(ClipRequest(generation: 1, text: "日志"), entries: entries) }
  await Task.yield()
  let replacement = [searchClip("新内容")]
  await index.prepare(replacement, generation: 2)
  _ = await stale.value
  #expect(await index.page(ClipRequest(generation: 1, text: ""), entries: entries) == nil)
  #expect(
    await index.page(ClipRequest(generation: 3, text: ""), entries: replacement)?.offsets == [0])
  #expect(await index.page(ClipRequest(generation: 1, text: "日志"), entries: entries) == nil)
  #expect(await index.find("xnr", entries: replacement, generation: 2) == [replacement[0].id])
}

@Test func hotQueriesReuseOnlyUnfilteredPositionsInTheSameGeneration() async {
  let search = ClipSearch()
  let body =
    String(repeating: "A", count: 5000) + " Càfé Latte " + String(repeating: "B", count: 5000)
  var entries = [
    searchClip("Résumé", "A", body: body),
    searchClip("Café Mocha", "B"),
    searchClip("ＣＡＦＥ ＬＡＴＴＥ", "B"),
    searchClip("cafeteria", "A"),
  ]
  entries[2].pinned = true
  let filtered = ClipRequest(
    generation: 1, text: "CAFÉ", criteria: ClipFilter(pinned: true, source: "B"))
  #expect(await search.page(filtered, entries: entries)?.offsets == [2])
  let all = ClipRequest(generation: 1, text: "cafe")
  let page = await search.page(all, entries: entries)
  #expect(page?.offsets == [2, 0, 1, 3])
  #expect(page?.sources == ["A", "B"] && page?.removable == 3)
  let longer = ClipRequest(generation: 1, text: "ｃａｆｅ latte")
  #expect(await search.page(longer, entries: entries)?.offsets == [2, 0])
  let differentSource = ClipRequest(
    generation: 1, text: "cafe latte", criteria: ClipFilter(source: "A"))
  #expect(await search.page(differentSource, entries: entries)?.offsets == [0])
  #expect(await search.page(filtered, entries: entries)?.offsets == [2])
  let frozen = entries
  let cancelled = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return await search.page(all, entries: frozen)
  }
  #expect(await cancelled.value == nil)
  entries.removeFirst()
  entries.reverse()
  let next = ClipRequest(generation: 2, text: longer.text)
  #expect(await search.page(next, entries: entries)?.offsets == [1])
  #expect(await search.page(all, entries: frozen) == nil)
}

@Test func chineseSearchPreviewFollowsInsertionAndRemoval() async {
  let index = ClipSearch()
  let baseline = ["七巧使用说明", "https://example.com", "#F47735BF"].map {
    searchClip($0, "示例文稿")
  }
  let note = searchClip("设计讨论纪要", "示例文稿")
  #expect(await index.find("sjtl", entries: baseline, generation: 1).isEmpty)
  let withNote = [note] + baseline
  for query in ["sjtl", "SJTL", "设计讨论", "shejitaolun"] {
    #expect(await index.find(query, entries: withNote, generation: 2) == [note.id])
  }
  #expect(await index.find("sjtl", entries: baseline, generation: 3).isEmpty)
}

@Test func lazySearchDiscardsStaleHistoryAndAcceptsLateInvalidation() async throws {
  let index = ClipSearch()
  let old = searchClip("旧内容")
  let new = searchClip("新内容")
  await index.prepare([old], generation: 1)
  await index.invalidate(before: 2)
  #expect(await index.page(ClipRequest(generation: 1, text: ""), entries: [old]) == nil)
  let browse = try #require(await index.page(ClipRequest(generation: 2, text: ""), entries: [new]))
  #expect(browse.offsets == [0])
  #expect(await index.find("新", entries: [new], generation: 2) == [new.id])
  await index.invalidate(before: 2)
  #expect(await index.find("旧", entries: [new], generation: 2).isEmpty)
}

@Test func evictedSearchRebuildsWithoutRevivingOlderHistory() async throws {
  let index = ClipSearch()
  let entries = [searchClip("北京"), searchClip("上海")]
  #expect(await index.find("bj", entries: entries, generation: 2) == [entries[0].id])
  await index.discardIndex()
  #expect(await index.page(ClipRequest(generation: 1, text: "北京"), entries: entries) == nil)
  #expect(await index.find("bj", entries: entries, generation: 2) == [entries[0].id])
  #expect(await index.find("上海", entries: entries, generation: 2) == [entries[1].id])
}
