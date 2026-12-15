#if PREVIEW_FIXTURES
  import AppKit

  @MainActor enum TransferStudy {
    @concurrent private static func reply() async -> String? { readLine() }

    // Only poll the isolated fixture. Never retry a product action or consume
    // file URLs here, which could change the sandbox access being tested.
    private static func incoming(
      _ board: NSPasteboard, after previous: Int, stage: String,
      matches: ([NSPasteboardItem]) -> Bool
    ) async throws -> Int {
      let deadline = ContinuousClock.now + .seconds(1)
      var delay = 1
      var sawOld = false
      while ContinuousClock.now < deadline {
        let before = board.changeCount
        if before <= previous {
          if !sawOld {
            sawOld = true
            FileHandle.standardError.write(Data("transfer old \(stage)\n".utf8))
          }
        } else if let items = board.pasteboardItems, matches(items),
          before == board.changeCount, ContinuousClock.now < deadline
        {
          return before
        }
        try await Task.sleep(for: .milliseconds(delay))
        delay = min(20, delay * 2)
      }
      FileHandle.standardError.write(Data("transfer timeout \(stage)\n".utf8))
      throw CocoaError(.fileReadCorruptFile)
    }

    static func run() async throws {
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else {
        throw CocoaError(.fileReadNoPermission)
      }
      let board = NSPasteboard.withUniqueName()
      defer { board.releaseGlobally() }
      let file = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString + ".txt")
      try Data("七巧跨进程".utf8).write(to: file, options: .withoutOverwriting)
      defer { try? FileManager.default.removeItem(at: file) }
      let model = Model()
      model.select(.paste)
      let text = NSPasteboard.PasteboardType.string.rawValue
      let html = NSPasteboard.PasteboardType.html.rawValue
      let link = NSPasteboard.PasteboardType.fileURL.rawValue
      let rich = [text: Data("七巧".utf8), html: Data("<i>七巧</i>".utf8)]
      let parts = [rich, [link: file.dataRepresentation], rich]
      let clip = Clip(
        parts: parts, title: "三项", source: "示例",
        size: parts.flatMap(\.values).reduce(0) { $0 + $1.count })
      model.history.entries = [clip]
      let writers = model.dragWriters(clip)
      guard writers.count == 3, board.writeObjects(writers) else {
        throw CocoaError(.fileWriteUnknown)
      }
      let outgoing = board.changeCount
      print(board.name.rawValue)
      fflush(nil)
      let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
      guard await reply() == "protected" else { throw CocoaError(.fileReadUnknown) }
      let marked = try await incoming(board, after: outgoing, stage: "protected") {
        $0.count == 2 && $0[0].types.contains(.html) && $0[1].types.contains(concealed)
      }
      guard model.acceptsClipDrop, !model.acceptClipDrop(board),
        board.changeCount == marked, model.history.entries.count == 1
      else { throw CocoaError(.fileReadCorruptFile) }
      print("protected=blocked")
      fflush(nil)
      guard await reply() == "clean" else { throw CocoaError(.fileReadUnknown) }
      let clean = try await incoming(board, after: marked, stage: "clean") {
        $0.count == 2 && $0[0].types.contains(.html) && !$0[1].types.contains(concealed)
          && $0[1].string(forType: .string) == "回读"
      }
      guard model.acceptClipDrop(board), board.changeCount == clean,
        model.history.entries.count == 2, !model.recording, !model.historyStorage.enabled,
        model.history.entries.first?.parts == [rich, [text: Data("回读".utf8)]]
      else {
        throw CocoaError(.fileReadCorruptFile)
      }
      print("incoming=2 order=ok html=ok recording=off persistence=off")
      fflush(nil)

      guard let message = await reply(), message.hasPrefix("mixed="),
        let id = UUID(uuidString: String(message.dropFirst("mixed=".count))),
        !model.shelfStorage.enabled, model.shelf.urls.isEmpty
      else { throw CocoaError(.fileReadCorruptFile) }
      let version = try await incoming(board, after: clean, stage: "mixed") {
        $0.count == 2 && $0[0].types.contains(.fileURL)
          && $0[1].string(forType: .string) == "对端混合文字"
      }
      let target = model.deck.selected
      guard model.acceptShelfBoard(board, to: .page(target), activate: false),
        board.changeCount == version
      else { throw CocoaError(.fileReadNoPermission) }
      // Acknowledge the synchronous capture before waiting for decoding. Never
      // read the board's URL ourselves, which could mask a lost sandbox grant.
      print("mixed=accepted")
      fflush(nil)
      guard await reply() == "peer-exited", board.changeCount != version,
        board.pasteboardItems?.isEmpty != false
      else { throw CocoaError(.fileReadCorruptFile) }
      await model.contentTask?.value
      let shelf = model.shelf
      guard model.deck.selected == target, shelf.urls.count == 2, shelf.missing.isEmpty,
        shelf.accesses.count == 2,
        shelf.accesses[shelf.urls[1]]?.content == .text("对端混合文字")
      else { throw CocoaError(.fileReadCorruptFile) }
      let received = shelf.urls[0]
      guard received.lastPathComponent == id.uuidString + ".txt",
        let access = shelf.accesses[received], access.content == nil, !access.isPromised,
        try Data(contentsOf: received) == Data(("对端文件 " + id.uuidString).utf8)
      else { throw CocoaError(.fileReadNoPermission) }
      print("shelf=2 order=ok text=ok board=cleared peer=exited access=retained bytes=ok")
      fflush(nil)
      let sample = Model()
      sample.shelf = shelf
      let rtf = file.deletingPathExtension().appendingPathExtension("rtf")
      try Data(#"{\rtf1\ansi\b Bold}"#.utf8).write(to: rtf, options: .withoutOverwriting)
      defer { try? FileManager.default.removeItem(at: rtf) }
      sample.shelf.urls.append(rtf)
      sample.shelfActionRunner.services.board = { board }
      print(board.name.rawValue)
      fflush(nil)
      for mode in ["rich", "plain"] {
        sample.copyShelfText(sample.shelf.urls, origin: sample.deck.selected, plain: mode == "plain")
        await sample.shelfActionRunner.wait()
        guard board.string(forType: .string) == "对端文件 \(id.uuidString)\n对端混合文字\nBold"
        else { throw CocoaError(.fileReadCorruptFile) }
        print("text-ready=" + mode)
        fflush(nil)
        guard await reply() == "text-read=" + mode else { throw CocoaError(.fileReadUnknown) }
      }
      try await verifyQueue(board, reverse: false)
      try await verifyQueue(board, reverse: true)
      try await verifyService(model)
    }

    // The peer reads a named pasteboard, never the user's general board.
    // Receipts stand in for explicit confirmation, not successful keystrokes.
    private static func verifyQueue(_ board: NSPasteboard, reverse: Bool) async throws {
      let clips = ["甲", "乙"].map { text in
        Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)]],
          title: text, source: "合成", size: text.utf8.count)
      }
      var order = [0, 0, 1, 0, 1].map { clips[$0].id }
      var queue = PasteQueue()
      for id in order { queue.enqueue(id) }
      if reverse {
        guard queue.flip(expected: queue.revision) else { throw CocoaError(.fileReadCorruptFile) }
        order.reverse()
      }
      for step in 0...order.count {
        guard let first = queue.ids.first, let clip = clips.first(where: { $0.id == first }),
          let write = PasteFormat.plain.write(clip, to: board, alwaysPlain: false)
        else { throw CocoaError(.fileWriteUnknown) }
        queue.prepare(first, change: write.version)
        print("queue-ready=\(step)")
        fflush(nil)
        guard await reply() == "queue-read=\(step)" else { throw CocoaError(.fileReadUnknown) }
        if step == 0 {
          let replaced = try await incoming(
            board, after: write.version, stage: reverse ? "reverse" : "forward"
          ) { $0.count == 1 && $0[0].string(forType: .string) == "外部改写" }
          guard board.changeCount == replaced else { throw CocoaError(.fileReadCorruptFile) }
        }
        let confirmed = queue.confirm(current: board.changeCount)
        guard confirmed == (step != 0), !queue.confirm(current: board.changeCount),
          queue.completed == Array(order.prefix(step)), queue.ids == Array(order.dropFirst(step))
        else { throw CocoaError(.fileReadCorruptFile) }
      }
      print("queue=5 replaced=retained retry=ok duplicateConfirm=blocked order=ok reverse=\(reverse)")
      fflush(nil)
    }

    private static func verifyService(_ model: Model) async throws {
      let board = NSPasteboard.withUniqueName()
      defer { board.releaseGlobally() }
      let original = model.deck.current
      guard model.deck.pages.count == 1, original.shelf.urls.count == 2,
        model.contentTask == nil else { throw CocoaError(.fileReadCorruptFile) }
      let originalBytes = try original.shelf.urls.map { try Data(contentsOf: $0) }
      let empty = board.changeCount
      print(board.name.rawValue)
      fflush(nil)
      guard await reply() == "service=ready items=3" else { throw CocoaError(.fileReadUnknown) }
      let version = try await incoming(board, after: empty, stage: "service") {
        $0.count == 3 && $0[0].types.contains(.string) && $0[1].types.contains(.URL)
          && $0[2].types.contains(.png)
      }
      guard model.receiveServiceContent(board, service: .new) == nil,
        model.contentTask != nil, board.changeCount == version
      else { throw CocoaError(.fileReadCorruptFile) }
      // Clear before yielding the main actor so delayed reads cannot pass by racing the sender.
      board.clearContents()
      guard board.changeCount != version, board.pasteboardItems?.isEmpty != false
      else { throw CocoaError(.fileReadCorruptFile) }
      print("service=accepted board=cleared")
      fflush(nil)
      await model.contentTask?.value
      guard await reply() == "service-peer-exited", model.deck.pages.count == 2,
        let prior = model.deck.pages.first, prior.id == original.id,
        prior.shelf.urls == original.shelf.urls, prior.shelf.missing == original.shelf.missing,
        prior.shelf.accesses.count == original.shelf.accesses.count,
        original.shelf.accesses.allSatisfy({ prior.shelf.accesses[$0.key] === $0.value }),
        try prior.shelf.urls.map({ try Data(contentsOf: $0) }) == originalBytes,
        let added = model.deck.pages.last, added.id != original.id, model.deck.selected == added.id
      else { throw CocoaError(.fileReadCorruptFile) }
      let shelf = added.shelf
      let urls = shelf.urls
      let text = "服务交接 🍊\n第二行"
      let address = "https://example.org/service?a=1&b=2"
      guard urls.count == 3, shelf.missing.isEmpty, shelf.accesses.count == 3,
        shelf.accesses[urls[0]]?.content == .text(text),
        try Data(contentsOf: urls[0]) == Data(text.utf8),
        case .link(let link)? = shelf.accesses[urls[1]]?.content, link.absoluteString == address,
        let plist = try PropertyListSerialization.propertyList(
          from: Data(contentsOf: urls[1]), format: nil) as? [String: String], plist["URL"] == address,
        case .png(let png)? = shelf.accesses[urls[2]]?.content
      else { throw CocoaError(.fileReadCorruptFile) }
      for bytes in [png, try Data(contentsOf: urls[2])] {
        guard bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
          let bitmap = NSBitmapImageRep(data: bytes), bitmap.pixelsWide == 2, bitmap.pixelsHigh == 1,
          let left = bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB),
          let right = bitmap.colorAt(x: 1, y: 0)?.usingColorSpace(.sRGB),
          left.redComponent > 0.8, left.greenComponent < 0.2,
          right.greenComponent > 0.8, right.redComponent < 0.2
        else { throw CocoaError(.fileReadCorruptFile) }
      }
      print("service=new sandbox=1 items=3 order=ok text=utf8 link=ok png=pixels old=unchanged board=cleared")
      fflush(nil)
    }
  }
#endif
