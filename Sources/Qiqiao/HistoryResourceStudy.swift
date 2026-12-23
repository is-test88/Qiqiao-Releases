#if PREVIEW_FIXTURES
  import AppKit
  import CoreImage
  import Security

  // Isolated app-process measurements. Only synthetic content and a private
  // named board. Print counts, timings and physical footprint only.
  @MainActor enum HistoryResourceStudy {
    static func run(host: Host) async {
      guard Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe",
        let task = SecTaskCreateFromSelf(nil),
        SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil)
          as? Bool == true else { exit(60) }
      let args = CommandLine.arguments.dropFirst()
      if args == ["--history-resource-study", "--workspace", "--snapshot", "--fixtures"] {
        await exerciseWorkspace(host)
      }
      if args == ["--history-resource-study", "--sheet-study"] {
        await exerciseSheet()
      }
      let mixed = args == ["--history-resource-study", "--mixed-reader-study"]
      if args == ["--history-resource-study", "--foreground-study"] || mixed {
        do {
          sample("launch")
          try await exerciseReading(mixed: mixed)
          try await Task.sleep(for: .seconds(6))
          sample("idle-6s")
          exit(0)
        } catch { print("QQMEM foreground=failed"); exit(74) }
      }
      guard args == ["--history-resource-study"] else { exit(60) }
      sample("launch")
      let index = ClipImageTextIndex()
      let entries = (0..<8).map { i -> Clip in
        autoreleasepool {
          guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1080,
            pixelsHigh: 720, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
          else { exit(62) }
          NSGraphicsContext.saveGraphicsState()
          defer { NSGraphicsContext.restoreGraphicsState() }
          NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
          NSColor.white.setFill()
          NSRect(x: 0, y: 0, width: 1080, height: 720).fill()
          for line in 0..<8 {
            let text = "项目记录     QIQIAO     \(8400 + i)     第 \(line + 1) 行"
            (text as NSString).draw(at: CGPoint(x: 72, y: 60 + 78 * line),
              withAttributes: [.font: NSFont.systemFont(ofSize: 34), .foregroundColor: NSColor.black])
          }
          guard let data = bitmap.representation(using: .png, properties: [:]) else { exit(63) }
          return Clip(parts: [[NSPasteboard.PasteboardType.png.rawValue: data]], title: "图片",
                      source: "示例", size: data.count)
        }
      }
      sample("fixture")
      let start = ContinuousClock.now
      let result = await index.sync(entries: entries) { batch in sample("recognized-\(batch.count)") }
      let hits = entries.enumerated().filter { i, clip in
        result[clip.id]?.contains(String(8400 + i)) == true
      }.count
      print("QQMEM results=\(hits)/\(entries.count) duration=\(start.duration(to: .now))")
      guard hits == entries.count else { exit(64) }
      sample("finished")
      try? await Task.sleep(for: .seconds(6))
      guard await index.snapshot().count == entries.count else { exit(65) }
      sample("idle-6s")
      await index.reset()
      try? await Task.sleep(for: .seconds(1))
      sample("reset")
      exit(0)
    }

    // Walk the actual user-facing actions. The sole file is an artificial
    // shelf input in the probe's sandbox, never a screenshot or a user's file.
    private static func exerciseReading(mixed: Bool) async throws {
      let payload = "qiqiao-4827"
      let image: CGImage = try autoreleasepool {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1080,
          pixelsHigh: 720, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
          isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap),
          let code = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(payload.utf8)])?.outputImage,
          let qr = CIContext(options: [.useSoftwareRenderer: true]).createCGImage(code, from: code.extent)
        else { throw CocoaError(.fileReadUnknown) }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 1080, height: 720).fill()
        let font = NSFont.monospacedSystemFont(ofSize: 28, weight: .semibold)
        for (i, line) in ["QIQIAO 4827", "Email: alice@example.com"].enumerated() {
          (line as NSString).draw(at: CGPoint(x: 48, y: 390 - i * 84),
            withAttributes: [.font: font, .foregroundColor: NSColor.black])
        }
        context.cgContext.interpolationQuality = .none
        context.cgContext.draw(qr, in: CGRect(x: 674, y: 194, width: qr.width * 12, height: qr.height * 12))
        guard let image = bitmap.cgImage else { throw CocoaError(.fileReadUnknown) }
        return image
      }
      let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
      try Flatten.encodePNG(image).write(to: url, options: .withoutOverwriting)
      defer { try? FileManager.default.removeItem(at: url) }
      sample("fixture")
      let start = ContinuousClock.now
      let text = try await Capture.recognize(image)
      guard String(decoding: text, as: UTF8.self).contains("4827") else { throw CocoaError(.fileReadCorruptFile) }
      print("QQMEM capture=ok elapsed=\(start.duration(to: .now))")
      sample("capture")
      let codes = try await ImageReading.screenCodes(image)
      let shelf = try await ImageReading.read(url)
      let editor = EditorReading()
      editor.begin(image, marks: [])
      await editor.task?.value
      let boxes = try await EditorRedactionFinder.find(in: image)
      guard codes.codes == [payload], shelf.codes == [payload], shelf.text.contains("4827"),
        shelf.issue == nil, editor.text.contains("4827"),
        boxes.contains(where: { $0.category == .email && $0.unitRect.contains(CGPoint(x: 0.30, y: 0.55)) })
      else { throw CocoaError(.fileReadCorruptFile) }
      print("QQMEM foreground=5/5 duration=\(start.duration(to: .now))")
      sample("finished")
      guard mixed else { return }
      let png = try Data(contentsOf: url)
      // A binary text reply and a structured QR reply must never be
      // confused, either in one burst or when reopening the idle reader.
      for pass in 1...2 {
        if pass == 2 { try await Task.sleep(for: .milliseconds(2500)) }
        async let background = ClipImageReader.shared.read(png)
        async let foreground = ImageReading.screenCodes(image)
        let (text, qr) = try await (background, foreground)
        guard text?.contains("4827") == true, qr.codes == [payload] else { throw CocoaError(.fileReadCorruptFile) }
        print("QQMEM interleaved=\(pass) text=ok qr=ok")
      }
    }

    private static func sample(_ stage: String) {
      var info = rusage_info_v4()
      let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
          proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
        }
      }
      guard result == 0 else { exit(61) }
      print("QQMEM \(stage) bytes=\(info.ri_phys_footprint) peak=\(info.ri_lifetime_max_phys_footprint)")
    }

    // A test runner uses the in-process fallback. Exercise the signed app's
    // real worker and ensure a delayed reply cannot replace a newer copy.
    private static func exerciseSheet() async -> Never {
      guard let binary = Bundle.main.executableURL else { exit(70) }
      let board = NSPasteboard.withUniqueName()
      let row = String(repeating: "18\t", count: 299)
      let bytes = Data((String(repeating: row + "36\r\n", count: 49_999) + row + "97\r\n").utf8)
      guard board.setData(bytes, forType: .string) else { board.releaseGlobally(); exit(71) }
      let name = board.name.rawValue, version = board.changeCount
      let start = ContinuousClock.now
      let read = await Clip.observe(name: name, version: version, sourceID: "com.microsoft.Excel")
      let duration = start.duration(to: .now)
      guard let read, read.count == 1, let packed = read.first?[SheetBlocks.tag],
        SheetBlocks(packed)?.unpack() == bytes else { board.releaseGlobally(); exit(72) }
      board.clearContents()
      let stale = await Task.detached {
        Clip.isolatedSheet(binary, name: name, version: version)
      }.value
      board.releaseGlobally()
      guard stale == nil else { exit(73) }
      print("QQSHEET rows=50000 columns=300 input=\(bytes.count) stored=\(packed.count) exact=1 stale=0 read=\(duration)")
      exit(0)
    }

    // Keep the same model alive through all rounds. A new process per
    // screenshot cannot tell us what stays resident after closing a window.
    private static func exerciseWorkspace(_ host: Host) async -> Never {
      host.capturePasteTarget = { _ in nil }
      host.panel.delegate = host
      let model = host.model
      model.shortcut.sampleBindings()
      func render() async {
        try? await Task.sleep(for: .milliseconds(150))
        host.panel.contentView?.layoutSubtreeIfNeeded()
        host.panel.contentView?.displayIfNeeded()
      }
      sample("launch")
      for pass in 1...5 {
        model.configure(.capture)
        host.show()
        for module in Module.allCases {
          model.configure(module)
          await render()
          guard host.panel.isVisible, model.tab == module, !model.settings else { exit(66) }
          sample("visit-\(pass)-\(module.rawValue)")
        }
        model.query = "存"
        await render()
        model.query = ""
        if pass == 1 {
          model.history.entries = (0..<10_000).map { i in
            let title = "七巧会议纪要 \(i)"
            let data = Data(title.utf8)
            return Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: data]],
                        title: title, source: "示例", size: data.count)
          }
        }
        model.select(.paste)
        await render()
        let request = ClipRequest(generation: model.historyGeneration, text: "qqhyjy")
        guard await model.historyPage(request)?.offsets.count == 10_000 else { exit(67) }
        sample("history-\(pass)")
        host.panel.performClose(nil)
        try? await Task.sleep(for: .seconds(1))
        guard !host.panel.isVisible, host.panel.contentView == nil else { exit(68) }
        sample("closed-\(pass)")
      }
      // Wait past the production search cache timeout without forcing eviction.
      try? await Task.sleep(for: .seconds(34))
      sample("idle-35s")
      exit(0)
    }
  }
#endif
