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
      if published && text == requested { appeared = true }
    }

    func run(model: Model, view: NSView) async {
      guard let task = SecTaskCreateFromSelf(nil),
        SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil)
          as? Bool == true,
        Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else { exit(60) }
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
