#if PREVIEW_FIXTURES
  import AppKit
  import CryptoKit

  @MainActor enum LocalActionStudy {
    static func run() async throws {
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else {
        throw CocoaError(.fileReadNoPermission)
      }
      let fm = FileManager.default
      let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      let folder = root.appendingPathComponent("导出")
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { try? fm.removeItem(at: root) }
      let files = ["图 1.txt", "第二页.txt", "🍊.txt"].map { root.appendingPathComponent($0) }
      for file in files { try Data(file.lastPathComponent.utf8).write(to: file) }
      try await ShelfContentStudy.run()
      try await ShelfIntentStudy.run()
      try await CycleProfileStudy.run()
      try await StartupStudy.run()
      try await WindowShotStudy.run()
      try await ShelfPromiseStudy.run()
      try await ShelfActionStudy.run()
      try await WatchStudy.run()
      try await LongCapture.verifySeamPanel()
      try await deckRoundTrip(files, root: root)
      let board = NSPasteboard.withUniqueName()
      defer { board.releaseGlobally() }
      try dragTriggers(files[0], board: board)
      try targetedIntake(files, board: board)
      try deferredIntake(files[0].standardizedFileURL)
      let initial = try ShelfCopy.write(files, paths: true, to: board)
      guard board.string(forType: .string) == files.map(\.path).joined(separator: "\n") else {
        throw CocoaError(.fileReadCorruptFile)
      }
      do {
        _ = try ShelfCopy.write([root.appendingPathComponent("missing")], paths: true, to: board)
        throw CocoaError(.fileWriteUnknown)
      } catch let error as CocoaError where error.code == .fileNoSuchFile {}
      guard board.changeCount == initial else { throw CocoaError(.fileWriteUnknown) }
      _ = try ShelfCopy.write(Array(files.prefix(2)), paths: false, to: board)
      let read = try ShelfIntake.files(from: board)
      var shelf = Shelf()
      guard shelf.insert(read + read) == 2, shelf.urls == Array(files.prefix(2)) else {
        throw CocoaError(.fileReadCorruptFile)
      }
      var preview = ShelfPreview()
      preview.open(files[1], in: shelf, selection: [files[0]])
      guard preview.current == files[1], preview.urls == [files[1]] else {
        throw CocoaError(.fileReadUnknown)
      }
      let clear = ShelfRemoval(shelf, selection: [])
      guard shelf.insert([files[2]]) == 1 else { throw CocoaError(.fileReadUnknown) }
      clear.apply(to: &shelf)
      preview.reconcile(shelf)
      guard preview.current == nil, shelf.urls == [files[2]] else {
        throw CocoaError(.fileReadUnknown)
      }
      let copies = try await ShelfFiles.copy(shelf.chosen([]), to: folder)
      guard copies.count == 1,
        try Data(contentsOf: copies[0]) == Data(files[2].lastPathComponent.utf8),
        files.allSatisfy({ fm.fileExists(atPath: $0.path) })
      else { throw CocoaError(.fileWriteUnknown) }
      print(
        "shelf paths=3 missing-preserved=1 intake=2 duplicate=0 preview=1 late=1 exported=1 originals=3"
      )
      let text = NSPasteboard.PasteboardType.string.rawValue
      let html = NSPasteboard.PasteboardType.html.rawValue
      let parts = [[text: Data("七巧".utf8), html: Data("<b>七巧</b>".utf8)]]
      let clip = Clip(parts: parts, title: "七巧", source: "示例", size: 19)
      guard let write = PasteFormat.automatic.write(clip, to: board, alwaysPlain: true),
        write.plain, board.string(forType: .string) == "七巧", board.data(forType: .html) == nil
      else { throw CocoaError(.fileReadCorruptFile) }
      var queue = PasteQueue()
      queue.enqueue(clip.id)
      queue.prepare(clip.id, change: write.version)
      guard let original = PasteFormat.original.write(clip, to: board, alwaysPlain: true),
        !original.plain, board.data(forType: .html) == parts[0][html],
        !queue.confirm(current: board.changeCount), queue.ids == [clip.id]
      else { throw CocoaError(.fileReadCorruptFile) }
      print("paste plain=1 original=1 stale-confirm=0 retained=1")
      try batchRoundTrip(board, clip)
      try DividerStudy.verify()
      try await BarStripStudy.verify()
      try await QuickSaveStudy.verify()
      try await ShotFeedbackStudy.verify()
      try await ClipPrivacyStudy.verify()
      try await ClipMigrationStudy.verify()
      try barRoundTrip(folder)
      try await imageRoundTrip(board, folder)
      let clock = ContinuousClock()
      let start = clock.now
      let wheel = try wheelRouting(invalid: files[0])
      var timedOut: Duration?
      wheel.trial.begin { timedOut = start.duration(to: clock.now) }
      try await retractStudy(files)
      guard let timedOut, timedOut >= .seconds(10), wheel.trial.remaining == 0 else {
        throw CocoaError(.fileReadUnknown)
      }
      print("wheel timeout", timedOut)
    }

    private static func wheelRouting(invalid: URL) throws -> Wheel {
      guard let id = WheelRuleEditor.applicationID(at: Bundle.main.bundleURL),
        id == "local.qiqiao.sandboxprobe", WheelRuleEditor.applicationID(at: invalid) == nil
      else { throw CocoaError(.fileReadCorruptFile) }
      let wheel = Wheel(canPost: { false }, foreground: { .init(pid: getpid(), id: id) })
      wheel.rules.allowlist = true
      wheel.rules[id] = .custom(WheelProfile(vertical: false, horizontal: true))
      guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
        wheel1: 1, wheel2: 3, wheel3: 0) else { throw CocoaError(.fileReadUnknown) }
      event.flags = []
      event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
      guard !wheel.handle(event), event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 1,
        event.getIntegerValueField(.scrollWheelEventDeltaAxis2) == -3 else { throw CocoaError(.fileReadUnknown) }
      wheel.rules[id] = .system
      guard !wheel.handle(event), event.getIntegerValueField(.scrollWheelEventDeltaAxis2) == -3,
        !wheel.enabled else { throw CocoaError(.fileReadUnknown) }
      print("wheel sandbox=1 bundle=1 fileRejected=1 customX=1 native=1 globalTap=0")
      print("wheel preflight ax=\(AXIsProcessTrusted()) post=\(CGPreflightPostEventAccess()) foregroundID=\(Wheel.Foreground.current()?.id != nil)")
      return wheel
    }

    private static func retractStudy(_ files: [URL]) async throws {
      let suite = "local.qiqiao.sandboxprobe.retract." + UUID().uuidString
      guard let defaults = UserDefaults(suiteName: suite) else {
        throw CocoaError(.fileReadUnknown)
      }
      defer { defaults.removePersistentDomain(forName: suite) }
      let settings = ShelfAutoHide(defaults: defaults)
      guard settings.afterCopy, settings.delay == 0 else { throw CocoaError(.fileReadCorruptFile) }
      settings.afterCopy = true
      settings.delay = 15
      let restored = ShelfAutoHide(defaults: defaults)
      guard restored.afterCopy, restored.delay == 15 else { throw CocoaError(.fileReadCorruptFile) }
      var page = ShelfDeck.Page(name: "临时样例")
      guard page.shelf.insert(files) == files.count else { throw CocoaError(.fileReadUnknown) }
      let timer = ShelfRetraction()
      defer { timer.invalidate() }
      let source = ShelfDrag.Handle()
      source.onDrag = timer.drag
      let clock = ContinuousClock()
      var events: [ContinuousClock.Instant] = []
      timer.hide = { events.append(clock.now) }
      timer.update(.init(page, restored))
      source.begin(1)
      source.end(1, operation: [])
      page.pinned = true
      timer.update(.init(page, restored))
      source.begin(2)
      source.end(2, operation: .copy)
      guard events.isEmpty else { throw CocoaError(.fileReadUnknown) }
      page.pinned = false
      timer.update(.init(page, restored))
      source.begin(3)
      source.end(3, operation: .copy)
      guard events.count == 1 else { throw CocoaError(.fileReadUnknown) }
      let start = clock.now
      timer.present(temporary: false)
      try await Task.sleep(for: .seconds(14))
      guard events.count == 1 else { throw CocoaError(.fileReadUnknown) }
      for _ in 0..<100 where events.count == 1 { try await Task.sleep(for: .milliseconds(50)) }
      guard events.count == 2, start.duration(to: events[1]) >= .seconds(15),
        page.shelf.urls == files
      else { throw CocoaError(.fileReadUnknown) }
      for file in files {
        guard try Data(contentsOf: file) == Data(file.lastPathComponent.utf8) else {
          throw CocoaError(.fileReadCorruptFile)
        }
      }
      print(
        "retract sandbox=1 syntheticDrag=1 cancelled=kept pinned=kept copy=hide idle15=hide references=3 originals=3"
      )
      print("retract elapsed \(start.duration(to: events[1]))")
    }

    private final class PromisedDrag: NSObject, NSPasteboardItemDataProvider {
      let file: URL
      private(set) var requests = 0

      init(file: URL) { self.file = file }

      func pasteboard(
        _ pasteboard: NSPasteboard?, item: NSPasteboardItem,
        provideDataForType type: NSPasteboard.PasteboardType
      ) {
        requests += 1
        item.setString(type == .fileURL ? file.absoluteString : "fixture", forType: type)
      }
    }

    private static func dragTriggers(_ file: URL, board: NSPasteboard) throws {
      let provider = PromisedDrag(file: file)
      defer { board.clearContents() }
      func check(_ types: [[NSPasteboard.PasteboardType]], allowed: Bool) throws {
        let items = try types.map { offered in
          let item = NSPasteboardItem()
          guard item.setDataProvider(provider, forTypes: offered) else {
            throw CocoaError(.fileWriteUnknown)
          }
          return item
        }
        let baseline = board.changeCount
        board.clearContents()
        guard board.writeObjects(items) else { throw CocoaError(.fileWriteUnknown) }
        let current = board.changeCount
        guard current != baseline,
          !ShelfDragGate.accepts(board, since: current),
          ShelfDragGate.accepts(board, since: baseline) == allowed,
          board.changeCount == current, provider.requests == 0
        else { throw CocoaError(.fileReadCorruptFile) }
      }
      try check([[.fileURL]], allowed: true)
      try check([[.string]], allowed: true)
      try check([[.fileURL], [.string]], allowed: true)
      try check([[.fileURL, .init("org.nspasteboard.ConcealedType")]], allowed: false)

      let suite = "local.qiqiao.sandboxprobe.trigger." + UUID().uuidString
      guard let defaults = UserDefaults(suiteName: suite) else {
        throw CocoaError(.fileReadUnknown)
      }
      defer { defaults.removePersistentDomain(forName: suite) }
      let settings = ShelfTriggerSettings(defaults: defaults)
      guard !settings.notch, !settings.shift, settings.shake, settings.corner == 0,
        settings.sensitivity == 1
      else {
        throw CocoaError(.fileReadCorruptFile)
      }
      settings.notch = true
      guard settings.enabled, settings.exclusions.add("example.ignored") else {
        throw CocoaError(.fileReadCorruptFile)
      }
      settings.shift = true
      settings.shake = true
      settings.corner = 4
      settings.sensitivity = 2
      guard let reopened = UserDefaults(suiteName: suite) else {
        throw CocoaError(.fileReadUnknown)
      }
      let restored = ShelfTriggerSettings(defaults: reopened)
      guard restored.notch, !restored.permitsSource("EXAMPLE.ignored"),
        !restored.permitsSource(nil),
        restored.permitsSource("example.allowed"), restored.shift, restored.shake,
        restored.corner == 4, restored.sensitivity == 2
      else {
        throw CocoaError(.fileReadCorruptFile)
      }

      var gesture = ShelfGesture()
      var shifts = 0
      for tick in 0...7 {
        if let trigger = gesture.sample(
          point: CGPoint(x: 120, y: 80), time: min(Double(tick) * 0.03, 0.20), shiftOnly: true,
          sensitivity: restored.sensitivity, allowShift: restored.shift, allowShake: restored.shake)
        {
          guard tick > 0, trigger == .shift else { throw CocoaError(.fileReadUnknown) }
          shifts += 1
        }
      }
      guard shifts == 1 else { throw CocoaError(.fileReadUnknown) }
      print(
        "trigger sandbox=1 privateBoard=1 unchanged=blocked file=1 text=1 mixed=1 protected=blocked payloadRequests=0 shakeDefault=1 settings=1 shift=1 notchPref=1 excluded=blocked unknown=blocked allowed=1"
      )
    }

    private static func deferredIntake(_ file: URL) throws {
      let model = Model()
      func check(_ target: ShelfTarget, accepted: Bool) throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let provider = PromisedDrag(file: file)
        let item = NSPasteboardItem()
        board.clearContents()
        guard item.setDataProvider(provider, forTypes: [.fileURL]),
          board.writeObjects([item]), provider.requests == 0
        else { throw CocoaError(.fileWriteUnknown) }
        let version = board.changeCount
        let before = model.deck.snapshot.layout
        let selected = model.deck.selected
        guard model.pasteFiles(from: board, to: target) == accepted,
          board.changeCount == version, provider.requests == (accepted ? 1 : 0)
        else { throw CocoaError(.fileReadUnknown) }
        if !accepted {
          guard model.deck.snapshot.layout == before, model.deck.selected == selected else {
            throw CocoaError(.fileWriteUnknown)
          }
        }
      }

      let closed = model.deck.selected
      try model.deck.create()
      let existing = model.deck.selected
      try model.deck.select(closed)
      try model.deck.close()
      try check(.page(closed), accepted: false)
      for _ in model.deck.pages.count..<ShelfDeck.maxPages { try model.deck.create() }
      guard model.deck.pages.count == ShelfDeck.maxPages else { throw CocoaError(.fileWriteUnknown) }
      try check(.new, accepted: false)
      // At capacity, an existing page must still receive the file.
      try check(.page(existing), accepted: true)
      guard model.deck.selected == existing, model.shelf.urls == [file],
        model.deck.pages.count == ShelfDeck.maxPages
      else { throw CocoaError(.fileReadCorruptFile) }
      print("intake-preflight sandbox=1 privateBoards=3 closedRequests=0 fullRequests=0 existingRequests=1")
    }

    private static func targetedIntake(_ files: [URL], board: NSPasteboard) throws {
      let model = Model()
      let first = model.deck.current.id
      let urls = files.map(\.standardizedFileURL)
      guard model.add([urls[0]], to: .page(first)) else { throw CocoaError(.fileReadUnknown) }
      let version = try ShelfCopy.write([urls[1]], paths: false, to: board)
      guard model.pasteFiles(from: board, to: .new),
        model.deck.pages.map({ $0.shelf.urls }) == [[urls[0]], [urls[1]]],
        model.deck.current.id != first, board.changeCount == version
      else { throw CocoaError(.fileReadCorruptFile) }
      let second = model.deck.current.id

      // Always address the non-selected page so a fallback to the current one is observable.
      guard model.add([urls[0], urls[2], urls[2]], to: .page(first)),
        model.deck.current.id == first,
        model.deck.pages.map({ $0.shelf.urls }) == [[urls[0], urls[2]], [urls[1]]]
      else { throw CocoaError(.fileReadCorruptFile) }
      try model.deck.select(second)
      guard model.pasteFiles(from: board, to: .page(first)), board.changeCount == version,
        model.deck.current.id == first,
        model.deck.pages.map({ $0.shelf.urls }) == [[urls[0], urls[2], urls[1]], [urls[1]]]
      else { throw CocoaError(.fileReadCorruptFile) }

      func reject(_ action: () -> Bool) throws {
        let before = model.deck.snapshot.layout
        let selected = model.deck.current.id
        let stamp = board.changeCount
        guard !action(), model.deck.current.id == selected, model.deck.snapshot.layout == before,
          board.changeCount == stamp
        else { throw CocoaError(.fileWriteUnknown) }
      }
      try model.deck.select(second)
      try reject { model.pasteFiles(from: board, to: .page(first)) }
      try reject { model.add([urls[2]], to: .page(first)) }
      try reject { model.add([urls[0].appendingPathExtension("missing")], to: .new) }

      let protected = NSPasteboardItem()
      board.clearContents()
      guard protected.setString(urls[0].absoluteString, forType: .fileURL),
        protected.setString("fixture", forType: .init("org.nspasteboard.ConcealedType")),
        board.writeObjects([protected])
      else { throw CocoaError(.fileWriteUnknown) }
      try reject { model.pasteFiles(from: board, to: .new) }
      guard model.note == ShelfIntakeError.protected.rawValue else {
        throw CocoaError(.fileReadUnknown)
      }
      let other = NSPasteboardItem()
      board.clearContents()
      guard other.setData(Data([1]), forType: .init("local.qiqiao.unsupported")),
        board.writeObjects([urls[0] as NSURL, other])
      else { throw CocoaError(.fileWriteUnknown) }
      try reject { model.pasteFiles(from: board, to: .new) }

      try model.deck.select(first)
      try model.deck.close()
      _ = try ShelfCopy.write([urls[0]], paths: false, to: board)
      try reject { model.pasteFiles(from: board, to: .page(first)) }
      try reject { model.add([urls[2]], to: .page(first)) }
      guard model.deck.current.id == second, model.deck.pages.count == 1,
        model.shelf.urls == [urls[1]], !model.recording, !model.shelfStorage.enabled
      else { throw CocoaError(.fileReadCorruptFile) }
      for file in files {
        guard try Data(contentsOf: file) == Data(file.lastPathComponent.utf8)
        else { throw CocoaError(.fileReadCorruptFile) }
      }
      print(
        "intake sandbox=1 privateBoard=1 new=1 directed=2 isolated=1 duplicates=blocked protected=blocked unsupported=blocked closed=blocked originals=3"
      )
    }

    private static func deckRoundTrip(_ files: [URL], root: URL) async throws {
      let urls = files.map(\.standardizedFileURL)
      let directory = root.appendingPathComponent("临时加密库", isDirectory: true)
      let key = SymmetricKey(size: .bits256)
      var deck = ShelfDeck()
      let first = deck.current.id
      guard deck.shelf.insert([urls[0]]) == 1 else { throw CocoaError(.fileReadUnknown) }
      try deck.create()
      let second = deck.current.id
      guard deck.shelf.insert(urls) == 3 else { throw CocoaError(.fileReadUnknown) }
      try deck.transfer(Set(urls.prefix(2)), to: first, copy: true)
      guard deck.pages.first?.shelf.urls == Array(urls.prefix(2)), deck.shelf.urls == urls else {
        throw CocoaError(.fileReadCorruptFile)
      }
      try deck.transfer([urls[2]], to: first, copy: false)
      guard deck.pages.first?.shelf.urls == urls, deck.shelf.urls == Array(urls.prefix(2)),
        deck.snapshot.files == urls
      else { throw CocoaError(.fileReadCorruptFile) }

      let writer = Vault(.shelf, directory: directory, testKey: key)
      do {
        try await writer.save(deck.snapshot)
      } catch {
        let reason = error as NSError
        print(
          "暂存架写入失败，请检查沙盒应用范围书签授权。", reason.domain, reason.code,
          reason.localizedDescription)
        throw error
      }
      let wrongKey = Vault(.shelf, directory: directory, testKey: SymmetricKey(size: .bits256))
      do {
        _ = try await wrongKey.load()
        throw CocoaError(.fileReadCorruptFile)
      } catch CryptoKitError.authenticationFailure {}
      let reader = Vault(.shelf, directory: directory, testKey: key)
      guard let snapshot = try await reader.load() else { throw CocoaError(.fileNoSuchFile) }
      guard snapshot.missing.isEmpty, snapshot.accesses.count == 3 else {
        print(
          "沙盒书签回读失败，无法解析文件或开启安全作用域。缺失", snapshot.missing.count,
          "已取得作用域", snapshot.accesses.count)
        throw CocoaError(.fileReadNoPermission)
      }
      var restored = try ShelfDeck(restoring: snapshot)
      let expected = urls.map { $0.resolvingSymlinksInPath() }
      guard restored.pages.map(\.id) == [first, second], restored.current.id == second,
        restored.pages.map({ $0.shelf.urls.map { $0.resolvingSymlinksInPath() } })
          == [expected, Array(expected.prefix(2))],
        restored.pages.map({ $0.shelf.accesses.count }) == [3, 2]
      else { throw CocoaError(.fileReadCorruptFile) }
      try restored.close()
      guard restored.pages.count == 1, restored.current.id == first, restored.shelf.urls.count == 3
      else { throw CocoaError(.fileReadCorruptFile) }
      try restored.reopen()
      guard restored.current.id == second, restored.pages.count == 2,
        restored.shelf.urls.map({ $0.resolvingSymlinksInPath() }) == Array(expected.prefix(2))
      else { throw CocoaError(.fileReadCorruptFile) }
      for file in files {
        guard try Data(contentsOf: file) == Data(file.lastPathComponent.utf8) else {
          throw CocoaError(.fileReadCorruptFile)
        }
      }
      print(
        "deck sandbox=1 pages=2 copy=1 move=1 unique=3 scopes=3 encryptedReload=1 reopen=1 originals=3"
      )
    }

    private static func barRoundTrip(_ folder: URL) throws {
      let original = folder.appendingPathComponent("合成分组.plist")
      let other = folder.appendingPathComponent("另一组.plist")
      let broken = folder.appendingPathComponent("损坏分组.plist")
      let rules = BarRules([
        "arrOfNormalHidden": ["甲 >>> local.fixture.a"],
        "arrOfForEverHidden": ["乙 >>> local.fixture.b"],
        "arrOfAlwaysDisplay": ["乙 >>> local.fixture.b", "甲 >>> local.fixture.a"],
      ])
      let replacement = BarRules(["arrOfAlwaysDisplay": ["丙 >>> local.fixture.c"]])
      try BarLibrary.save(rules, to: original)
      let bytes = try Data(contentsOf: original)
      guard try BarRules.decode(bytes) == rules else { throw CocoaError(.fileReadCorruptFile) }
      try BarLibrary.save(replacement, to: other)
      guard try BarRules.decode(Data(contentsOf: other)) == replacement,
        (try? BarLibrary.save(replacement, to: original)) == nil,
        try Data(contentsOf: original) == bytes
      else { throw CocoaError(.fileWriteUnknown) }

      var library = BarLibrary()
      try library.load([original])
      let prior = library.layouts
      guard prior.profiles.count == 1, prior.selected == prior.profiles.first,
        prior.selected?.rules == rules, library.canUndo
      else { throw CocoaError(.fileReadCorruptFile) }
      try Data("invalid plist".utf8).write(to: broken)
      guard (try? library.load([other, broken])) == nil,
        library.layouts.profiles == prior.profiles, library.layouts.selected == prior.selected,
        library.canUndo
      else { throw CocoaError(.fileReadCorruptFile) }
      let backup = folder.appendingPathComponent("备份校验.plist")
      guard let request = library.pendingClear,
        try !library.clear(request, backup: nil),
        (try? library.clear(request, backup: original)) == nil,
        library.pendingClear == request, try Data(contentsOf: original) == bytes,
        try library.clear(request, backup: backup),
        library.layouts.selected?.rules.hasRules == false
      else { throw CocoaError(.fileWriteUnknown) }
      var recovered = BarLibrary()
      try recovered.load([backup])
      library.undo()
      guard recovered.layouts.selected?.rules == rules, library.layouts.selected == prior.selected,
        (try? library.clear(request, backup: backup)) == nil
      else { throw CocoaError(.fileReadCorruptFile) }
      let c = Catalog()
      let app = Target(pid: getpid(), name: "设计工具", detail: "", appOnly: true, bundle: "demo")
      c.applyRules(BarRules(["arrOfAlwaysDisplay": ["设计工具 >>> demo"]]))
      c.refreshBar(apps: { [app] }, authorization: { .sandbox }) { _ in fatalError("unexpected scan") }
      guard let match = c.filtered("sjgj").first, match.appOnly else { throw CocoaError(.fileReadCorruptFile) }
      let revision = c.recentRevision
      c.rememberBar(match, query: "sjgj", section: .always, revision: revision)
      c.clear()
      c.refreshBar(apps: { [app] }, authorization: { .sandbox }) { _ in fatalError("unexpected scan") }
      guard let recent = c.barRecents.recent(in: c.rows).first, recent.id != match.id,
        recent.appOnly, c.barRecents.lastQuery == "sjgj" else { throw CocoaError(.fileReadCorruptFile) }
      c.clearBarRecents()
      c.rememberBar(match, query: "sjgj", section: .always, revision: revision)
      guard c.barRecents.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
      print("bar sandbox=1 backup=verified restore=1 cancellation=1 recent=refreshed late=ignored")
      library.undo()
      guard library.layouts.profiles.isEmpty, library.layouts.selected == nil else {
        throw CocoaError(.fileReadCorruptFile)
      }
      print("bar sandbox=1 roundTrip=1 overwrite=blocked batch=rolledBack undo=1")
    }

    private static func batchRoundTrip(_ board: NSPasteboard, _ rich: Clip) throws {
      let tag = NSPasteboard.PasteboardType.string.rawValue
      let other = Clip(parts: [[tag: Data("第二项".utf8)]], title: "第二项", source: "合成", size: 9)
      var history = History()
      history.entries = [other, rich]
      let rows = ClipRows(entries: history.entries, offsets: [1, 0])
      var batch = ClipBatch()
      batch.toggle(other)
      batch.toggle(rich)
      let selection = try batch.resolve(in: history, visible: rows)
      let combined = try selection.combined(plain: false)
      guard combined.restore(to: board), let copy = Clip.read(board, source: "合成"),
        copy.parts == rich.parts + other.parts
      else { throw CocoaError(.fileReadCorruptFile) }
      let text = try selection.combined(plain: true)
      guard text.restore(to: board), board.string(forType: .string) == "七巧\n第二项" else {
        throw CocoaError(.fileReadCorruptFile)
      }
      var queue = PasteQueue()
      selection.enqueue(into: &queue)
      guard queue.ids == [rich.id, other.id] else { throw CocoaError(.fileReadCorruptFile) }
      history.entries[0].pinned = true
      do {
        try selection.apply(.deleteUnpinned, to: &history)
        throw CocoaError(.fileWriteUnknown)
      } catch ClipBatch.Failure.stale {}
      guard history.entries.count == 2 else { throw CocoaError(.fileWriteUnknown) }
      print(
        "batch privateBoard=1 displayOrder=1 preservedHTML=1 newline=1 queue=1 staleDelete=blocked")
    }

    private static func imageRoundTrip(_ board: NSPasteboard, _ folder: URL) async throws {
      guard
        let ctx = CGContext(
          data: nil, width: 800, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { throw ClipImage.Failure.encoding }
      ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
      ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 720))
      ctx.setFillColor(red: 0.86, green: 0.08, blue: 0.04, alpha: 1)
      for x in [165, 305] {
        ctx.fillEllipse(in: CGRect(x: x, y: 110, width: 330, height: 430))
      }
      ctx.setFillColor(red: 0.32, green: 0.15, blue: 0.07, alpha: 1)
      ctx.fill(CGRect(x: 390, y: 480, width: 20, height: 105))
      ctx.setFillColor(red: 0.14, green: 0.56, blue: 0.13, alpha: 1)
      ctx.fillEllipse(in: CGRect(x: 405, y: 540, width: 113, height: 57))
      guard let apple = ctx.makeImage() else { throw ClipImage.Failure.encoding }
      let input = try await ClipImage.output(apple)
      guard input.restore(to: board), let clip = Clip.read(board, source: "合成图片") else {
        throw ClipImage.Failure.corrupt
      }
      let source = try await ClipImage.render(clip)
      let foreground = try await ClipForeground.removeBackground(source)
      var transform = ClipImage.Transform()
      transform.apply(.right)
      let rotated = try await ClipImage.render(foreground, transform: transform)
      let output = try await ClipImage.output(rotated)
      guard output.restore(to: board), let png = board.data(forType: .png) else {
        throw ClipImage.Failure.encoding
      }
      let target = folder.appendingPathComponent("图片副本.png")
      try await Editor.write(png, target)
      guard let file = NSBitmapImageRep(data: try Data(contentsOf: target)),
        file.pixelsWide == 720, file.pixelsHigh == 800,
        let corner = file.colorAt(x: 1, y: 1), corner.alphaComponent < 0.05,
        let middle = file.colorAt(x: 360, y: 400), middle.alphaComponent > 0.95,
        clip.parts == input.parts
      else { throw ClipImage.Failure.corrupt }
      let pending = try CaptureImageImport(board: board)
      let imported = try await pending.load()
      let disk = try await CaptureImageImport(file: target).load()
      let shadow = try await ShotShadow.render(imported.image)
      guard imported.image.width == 720, imported.image.height == 800,
        disk.image.width == 720, disk.image.height == 800,
        shadow.width == 800, shadow.height == 880,
        NSBitmapImageRep(cgImage: shadow).colorAt(x: 0, y: 0)?.alphaComponent == 0
      else { throw ClipImage.Failure.corrupt }
      board.clearContents()
      guard board.setString("new", forType: .string) else { throw ClipImage.Failure.encoding }
      do {
        _ = try await pending.load()
        throw ClipImage.Failure.corrupt
      } catch CaptureImageImport.Failure.changed {}
      guard board.string(forType: .string) == "new" else { throw ClipImage.Failure.corrupt }
      print("shot sandbox=1 privateBoard=1 file=1 shadow=800x880 corner=transparent stale=blocked")
      let restored = try await ClipImage.render(source, transform: transform)
      guard NSBitmapImageRep(cgImage: restored).colorAt(x: 1, y: 1)?.alphaComponent == 1 else {
        throw ClipImage.Failure.corrupt
      }
      print(
        "image sandbox=1 privateBoard=1 rotated=720x800 png=1 corner=transparent center=opaque backgroundRestored=1"
      )
    }
  }
#endif
