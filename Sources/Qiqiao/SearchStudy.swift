#if PREVIEW_FIXTURES
  import AppKit
  import Security
  import os

  // Render the actual panel with synthetic in-memory history. Never open storage or read the pasteboard.
  @MainActor final class SearchStudy {
    static let input = Notification.Name("QiqiaoStudyInput")
    static let shared = SearchStudy()
    private let trace = OSSignposter(
      subsystem: "local.qiqiao.sandboxprobe", category: "SearchStudy")
    private var requested: String?
    private var expected = 0
    private var appeared = false
    private var published = false
    private var initial: [Int]?
    private var showing: String?
    private var began = ContinuousClock.now
    private var queryMS = 0.0

    private func elapsed() -> Double {
      let d = began.duration(to: .now).components
      return Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15
    }
    func result(_ page: ClipPage) {
      guard page.request.text == requested else { return }
      guard page.offsets.count == expected else { exit(61) }
      queryMS = elapsed()
      trace.emitEvent("Results ready")
      published = true
    }
    func updated(_ text: String?) {
      showing = text
      if published && text == requested { appeared = true }
    }

    func firstDisplayed(_ page: ClipPage?) {
      if page?.request.text == requested, page?.complete == false { initial = page?.offsets }
    }

    private func rapidQueries(model: Model, view: NSView) async {
      let words = Array("周会用户反馈提交评审上海北京深圳杭州成都南京厦门福州大连")
      model.history.entries = (0..<10_000).map { i in
        let n = words.count
        let title = "团队确认" + String([words[i % n], words[i / n % n], words[i / n / n]]) + "文档以后提交反馈"
        let data = Data(title.utf8)
        return Clip(parts: [["public.utf8-plain-text": data]], title: title, source: "示例",
                    size: data.count, pinned: i.isMultiple(of: 17))
      }
      func input(_ text: String, count: Int) {
        requested = text
        expected = count
        initial = nil
        published = false
        appeared = false
        began = .now
        NotificationCenter.default.post(name: Self.input, object: text)
      }
      func wait(until done: () -> Bool) async {
        while !done() {
          guard elapsed() < 10_000 else { exit(71) }
          try? await Task.sleep(for: .milliseconds(2))
        }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
      }
      try? await Task.sleep(for: .milliseconds(180))
      input("tdqr", count: 10_000)
      await wait { initial != nil || appeared }
      let first = elapsed()
      guard let offsets = initial, !offsets.isEmpty,
        offsets == offsets.indices.map({ $0 * 17 }),
        let commands = (view.window as? Popup)?.clipCommands,
        commands.perform?(.selectAll) == true, model.note.contains("正在搜索")
      else { exit(72) }
      print("rapid first_ms", first, "rows", offsets.count, "pinned=first selectAll=blocked")
      // Replace the query while its full pinyin index is still building.
      input("没有这条记录", count: 0)
      await wait { appeared }
      print("rapid literal_after_pinyin_ms", elapsed())
      for query in ["tdq", "文档", "tdqr", "提交反馈"] {
        input(query, count: 10_000)
        try? await Task.sleep(for: .milliseconds(16))
      }
      input("", count: 10_000)
      await wait { appeared }
      print("rapid cleared_ms", elapsed())
      await model.clipSearch.prepare(model.history.entries, generation: model.historyGeneration)
      try? await Task.sleep(for: .milliseconds(140))
      guard showing == "" else { exit(73) }
      input("没有这条记录", count: 0)
      await wait { appeared }
      input("tdqr", count: 10_000)
      await wait { appeared }
      print("rapid latest=correct empty=cleared stale=none final=10000")
    }

    func run(model: Model, view: NSView) async {
      guard let task = SecTaskCreateFromSelf(nil),
        SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil)
          as? Bool == true,
        Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else { exit(60) }
      if CommandLine.arguments.contains("--rapid-queries") {
        await rapidQueries(model: model, view: view)
        NSApp.terminate(nil)
        return
      }
      let entries = (0..<10000).map { i in
        let title = (i % 2 == 0 ? "设计讨论 " : "项目记录 ") + String(i)
        return Clip(
          parts: [["public.utf8-plain-text": Data(title.utf8)]], title: title, source: "示例文稿",
          size: title.utf8.count)
      }
      began = .now
      model.history.entries = entries
      await model.clipSearch.prepare(entries, generation: model.historyGeneration)
      print("cold_to_index_ms", elapsed())
      let cases = [
        ("sjtl", 5000), ("项目记录 9999", 1), ("未命中", 0), ("xiangmu", 5000), ("示例文稿", 10000),
      ]
      guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(63) }
      var timings = [Double]()
      var queries = [Double]()
      var layout = [Double]()
      let captureAll = CommandLine.arguments.contains("--capture-every-frame")
      for n in 0..<100 {
        let (text, count) = cases[n % cases.count]
        requested = text
        expected = count
        published = false
        appeared = false
        let interval = trace.beginInterval("Search to display")
        began = .now
        NotificationCenter.default.post(name: Self.input, object: text)
        while !appeared {
          if elapsed() > 5000 {
            print("timeout", n)
            exit(62)
          }
          try? await Task.sleep(for: .milliseconds(1))
        }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let display = elapsed()
        trace.endInterval("Search to display", interval)
        layout.append(display)
        if n < cases.count || captureAll { view.cacheDisplay(in: view.bounds, to: image) }
        let total = elapsed()
        queries.append(queryMS)
        timings.append(total)
        print("frame", n, count, queryMS, display, total)
        if n < cases.count, let data = image.representation(using: .png, properties: [:]) {
          print("png", n, data.base64EncodedString())
        }
      }
      for (name, samples) in [
        ("input_to_result", queries), ("input_to_display_call", layout),
        ("including_capture", timings),
      ] {
        let ordered = samples.sorted()
        print(name, "n", ordered.count, "p50", ordered[49], "p95", ordered[94], "max", ordered[99])
      }
      NSApp.terminate(nil)
    }
  }
#endif
