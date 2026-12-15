#if PREVIEW_FIXTURES
  import AppKit

  @MainActor enum ShelfContentStudy {
    private enum Failure: Error {
      case image, board, sensitive, rejected, focus, mixed, text, link, cleanup, original
    }

    private static func png() throws -> Data {
      guard
        let bitmap = NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 1, bitsPerSample: 8,
          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
          bytesPerRow: 0, bitsPerPixel: 0)
      else { throw Failure.image }
      bitmap.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: 0, y: 0)
      bitmap.setColor(NSColor(deviceRed: 0, green: 1, blue: 0, alpha: 1), atX: 1, y: 0)
      guard let bytes = bitmap.representation(using: .png, properties: [:]) else {
        throw Failure.image
      }
      return bytes
    }

    static func run() async throws {
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else { throw CocoaError(.fileReadNoPermission) }
      let fm = FileManager.default
      let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      try fm.createDirectory(at: root, withIntermediateDirectories: false)
      defer { try? fm.removeItem(at: root) }
      let original = root.appendingPathComponent("保留原件.txt").standardizedFileURL
      let bytes = Data("原件".utf8)
      try bytes.write(to: original)
      let board = NSPasteboard.withUniqueName()
      defer { board.releaseGlobally() }
      let model = Model()
      let target = model.deck.selected
      try model.deck.create()
      let focus = model.deck.selected
      let secret = NSPasteboardItem()
      board.clearContents()
      guard secret.setString("跳过", forType: .string),
        secret.setString("1", forType: .init("org.nspasteboard.ConcealedType")),
        board.writeObjects([secret])
      else { throw Failure.board }
      _ = model.acceptShelfBoard(board, to: .page(target), activate: false)
      await model.contentTask?.value
      guard model.deck.pages.allSatisfy({ $0.shelf.urls.isEmpty }), model.deck.selected == focus
      else { throw Failure.sensitive }

      let text = "七巧 🍊\n第二行"
      let address = "https://example.org/qiqiao?test=1&item=2"
      let note = NSPasteboardItem()
      let link = NSPasteboardItem()
      let image = NSPasteboardItem()
      let file = NSPasteboardItem()
      board.clearContents()
      guard note.setString(text, forType: .string), link.setString(address, forType: .URL),
        image.setData(try png(), forType: .png),
        file.setString(original.absoluteString, forType: .fileURL),
        board.writeObjects([note, link, image, file])
      else { throw Failure.board }
      let version = board.changeCount
      guard model.acceptShelfBoard(board, to: .page(target), activate: false)
      else { throw Failure.rejected }
      await model.contentTask?.value
      guard board.changeCount == version, model.deck.selected == focus, target != focus,
        model.shelf.urls.isEmpty
      else { throw Failure.focus }
      try model.deck.select(target)
      // Return only URLs. Retaining a Shelf or ShelfAccess here would extend the files' lifetime.
      let temporary = try inspect(model.shelf, original: original, text: text, address: address)
      for url in temporary + [original] { model.remove(url) }
      let deadline = ContinuousClock.now.advanced(by: .seconds(2))
      while temporary.contains(where: { fm.fileExists(atPath: $0.path) }) {
        guard ContinuousClock.now < deadline else { throw Failure.cleanup }
        try await Task.sleep(for: .milliseconds(25))
      }
      guard model.shelf.urls.isEmpty, model.shelf.accesses.isEmpty else { throw Failure.cleanup }
      guard try Data(contentsOf: original) == bytes else { throw Failure.original }
      print(
        "content sandbox=1 text=utf8 link=webloc image=png mixed=4 focus=preserved sensitive=blocked cleanup=3 original=unchanged"
      )
    }

    private static func inspect(_ shelf: Shelf, original: URL, text: String, address: String) throws
      -> [URL]
    {
      guard shelf.urls.count == 4, shelf.urls.contains(original),
        shelf.accesses[original]?.content == nil
      else { throw Failure.mixed }
      let temporary = shelf.urls.filter { $0 != original }
      guard Set(temporary.map(\.pathExtension)) == ["txt", "webloc", "png"]
      else { throw Failure.mixed }
      for url in temporary {
        let data = try Data(contentsOf: url)
        switch shelf.accesses[url]?.content {
        case .text(let value):
          guard url.pathExtension == "txt", value == text, data == Data(text.utf8)
          else { throw Failure.text }
        case .link(let value):
          let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
          guard url.pathExtension == "webloc", value.absoluteString == address,
            (plist as? [String: String])?["URL"] == address
          else { throw Failure.link }
        case .png(let value):
          guard url.pathExtension == "png" else { throw Failure.image }
          // PNG metadata and compression may change when exporting a sanitized image.
          for png in [value, data] {
            guard png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
              let bitmap = NSBitmapImageRep(data: png), bitmap.pixelsWide == 2,
              bitmap.pixelsHigh == 1,
              let left = bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB),
              let right = bitmap.colorAt(x: 1, y: 0)?.usingColorSpace(.sRGB),
              left.redComponent > 0.8, left.greenComponent < 0.2,
              right.greenComponent > 0.8, right.redComponent < 0.2
            else { throw Failure.image }
          }
        case nil:
          throw Failure.mixed
        }
      }
      return temporary
    }
  }
#endif
