#if PREVIEW_FIXTURES
  import AppKit
  import AppIntents

  // Direct model calls only. System Shortcuts discovery and execution need a separate test.
  @MainActor enum ShelfIntentStudy {
    private enum Failure: Error { case setup, create, open, text, link, image, files, accepted, changed }

    private static func image() throws -> Data {
      guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)
      else { throw Failure.image }
      bitmap.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: 0, y: 0)
      guard let data = bitmap.representation(using: .png, properties: [:]) else { throw Failure.image }
      return data
    }

    private static func reject(_ request: ShelfIntentRequest, in model: Model) async throws {
      let before = model.deck
      do {
        try await model.performShelfIntent(request)
      } catch {
        let after = model.deck
        guard before.selected == after.selected, before.fileRevision == after.fileRevision,
          before.pages.count == after.pages.count
        else { throw Failure.changed }
        for (a, b) in zip(before.pages, after.pages) {
          guard a.id == b.id, a.name == b.name, a.pinned == b.pinned, a.list == b.list,
            a.color == b.color, a.shelf.urls == b.shelf.urls, a.shelf.missing == b.shelf.missing,
            a.shelf.accesses.mapValues(ObjectIdentifier.init) == b.shelf.accesses.mapValues(ObjectIdentifier.init)
          else { throw Failure.changed }
        }
        return
      }
      throw Failure.accepted
    }

    static func run() async throws {
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else { throw CocoaError(.fileReadNoPermission) }
      let suite = "local.qiqiao.sandboxprobe.intents." + UUID().uuidString
      guard let prefs = UserDefaults(suiteName: suite),
        let link = URL(string: "https://example.invalid/shelf?q=1")
      else { throw Failure.setup }
      defer { prefs.removePersistentDomain(forName: suite) }
      let model = Model(clipDefaults: prefs, menuDefaults: prefs)
      guard !model.shelfStorage.enabled, model.deck.pages.count == 1, model.shelf.urls.isEmpty
      else { throw Failure.setup }
      try await ShelfIntentBridge.$fixture.withValue(model) {
        let create = CreateShelfIntent()
        create.name = "指令测试"
        _ = try await create.perform()
        let created = model.deck.selected
        let open = OpenShelfIntent()
        open.name = "暂存架"
        _ = try await open.perform()
        guard model.deck.selected != created else { throw Failure.open }
        let text = AddShelfTextIntent()
        text.text = "测试正文"
        text.destination = .named
        text.name = "指令测试"
        _ = try await text.perform()
        guard model.deck.selected == created else { throw Failure.text }
        let web = AddShelfLinkIntent()
        web.link = link
        web.name = "暂存架"
        web.destination = .current
        _ = try await web.perform()
        let picture = AddShelfImageIntent()
        picture.image = IntentFile(data: try image(), filename: "red.png", type: .png)
        picture.destination = .current
        _ = try await picture.perform()
        guard model.deck.selected == created, model.shelf.urls.count == 3 else { throw Failure.image }
        let copies = AddShelfFilesIntent()
        copies.files = [IntentFile(data: Data([4, 2]), filename: "sample.bin", type: .data)]
        copies.destination = .new
        _ = try await copies.perform()
        guard model.deck.pages.count == 3, let file = model.shelf.urls.first,
          try Data(contentsOf: file) == Data([4, 2]) else { throw Failure.files }
      }
      print("intent-perform sandbox=1 actions=6 fixture=isolated system=untested")
      model.deck = ShelfDeck()
      let original = model.deck.selected
      let name = "素材盒"
      let text = "七巧 🍊\n第二行"
      try await model.performShelfIntent(.create(name))
      guard model.deck.pages.count == 2, let page = model.deck.pages.first(where: { $0.name == name }),
        page.id != original, page.shelf.urls.isEmpty
      else { throw Failure.create }
      try model.deck.select(original)
      try await model.performShelfIntent(.open(.named(name)))
      guard model.deck.selected == page.id else { throw Failure.open }
      try await model.performShelfIntent(.text(text, .current))
      guard model.deck.selected == page.id, model.shelf.urls.count == 1,
        let note = model.shelf.urls.first, model.shelf.accesses[note]?.content == .text(text),
        try Data(contentsOf: note) == Data(text.utf8)
      else { throw Failure.text }

      try await model.performShelfIntent(.link(link, .new))
      guard model.deck.pages.count == 3,
        let added = model.deck.pages.first(where: { $0.id != original && $0.id != page.id }),
        added.shelf.urls.count == 1, let url = added.shelf.urls.first,
        added.shelf.accesses[url]?.content == .link(link)
      else { throw Failure.link }
      try model.deck.select(original)
      try await model.performShelfIntent(.image(try image(), .named(name)))
      guard model.deck.pages.count == 3,
        model.deck.pages.first(where: { $0.id == original })?.shelf.urls.isEmpty == true,
        let target = model.deck.pages.first(where: { $0.id == page.id }),
        target.shelf.urls.count == 2, target.shelf.urls.contains(note),
        let png = target.shelf.urls.first(where: { $0 != note }),
        case .png(let data) = target.shelf.accesses[png]?.content,
        let bitmap = NSBitmapImageRep(data: data), bitmap.pixelsWide == 1, bitmap.pixelsHigh == 1,
        let pixel = bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB),
        pixel.redComponent > 0.8, pixel.greenComponent < 0.2
      else { throw Failure.image }

      try model.deck.select(original)
      let copies = ["第一份", "第二份"].map { ShelfIntentFile(name: "同名.txt", data: Data($0.utf8)) }
      try await model.performShelfIntent(.files(copies, .current))
      let files = model.shelf.urls
      guard model.deck.selected == original, model.deck.pages.count == 3,
        files.count == 2, Set(files).count == 2,
        files.allSatisfy({ model.shelf.accesses[$0]?.isPromised == true }),
        try Set(files.map { try Data(contentsOf: $0) }) == Set(copies.map(\.data))
      else { throw Failure.files }

      try await reject(.open(.named("不存在")), in: model)
      try await reject(.create(name), in: model)
      try await reject(.text("", .new), in: model)
      try await reject(.link(URL(fileURLWithPath: "/"), .new), in: model)
      try await reject(.image(Data(), .new), in: model)
      let tooMany = (0..<33).map { ShelfIntentFile(name: "item-\($0).txt", data: Data([1])) }
      try await reject(.files(tooMany, .new), in: model)
      // Shared backing bytes keep this 64 MiB aggregate check inexpensive.
      let block = Data(repeating: 1, count: 2 * 1024 * 1024 + 1)
      let tooLarge = (0..<32).map { ShelfIntentFile(name: "item-\($0).bin", data: block) }
      try await reject(.files(tooLarge, .new), in: model)
      print(
        "shelf-intents sandbox=1 direct=1 shortcuts=untested open=1 create=1 text=1 link=1 image=1 files=2 sameName=distinct limits=checked rejected=7 unchanged=1"
      )
    }
  }
#endif
