#if PREVIEW_FIXTURES
  import AppKit

  @MainActor enum WatchStudy {
    private enum Failure: Error {
      case image, timeout, registration, focus, intake, pause, removal, originals
    }

    static func run() async throws {
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else { throw CocoaError(.fileReadNoPermission) }
      let fm = FileManager.default
      let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      try fm.createDirectory(at: folder, withIntermediateDirectories: false)
      defer { try? fm.removeItem(at: folder) }

      var originals: [URL: Data] = [:]
      @discardableResult
      func write(_ name: String) throws -> URL {
        let file = folder.appendingPathComponent(name + ".png")
        guard let bitmap = NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
          bytesPerRow: 0, bitsPerPixel: 0)
        else { throw Failure.image }
        bitmap.setColor(NSColor(deviceWhite: CGFloat(originals.count) / 8, alpha: 1), atX: 0, y: 0)
        guard let data = bitmap.representation(using: .png, properties: [:]), !data.isEmpty
        else { throw Failure.image }
        try data.write(to: file, options: .atomic)
        originals[file] = data
        return file
      }

      try write("截屏2026-01-01 10.00.00")
      let model = Model()
      let watch = model.folderWatch
      defer { watch.stop() }
      let target = model.deck.selected
      try model.deck.create()
      let focus = model.deck.selected
      guard focus != target else { throw Failure.focus }

      let deadline = ContinuousClock.now.advanced(by: .seconds(6))
      func wait(until condition: () -> Bool) async throws {
        while !condition() {
          guard ContinuousClock.now < deadline else { throw Failure.timeout }
          try await Task.sleep(for: .milliseconds(25))
        }
      }

      func received() -> [URL] {
        model.deck.pages.first { $0.id == target }?.shelf.urls ?? []
      }
      func check(_ expected: [URL]) throws {
        guard model.deck.selected == focus, model.shelf.urls.isEmpty else { throw Failure.focus }
        let actual = received()
        guard actual.count == expected.count,
          Set(actual.map { $0.resolvingSymlinksInPath() })
            == Set(expected.map { $0.resolvingSymlinksInPath() })
        else { throw Failure.intake }
      }

      watch.start(folder: folder, page: target, filter: .screenshots, keyword: "", model: model)
      try await wait { watch.rows.first.map { $0.ready && !$0.paused } == true }
      guard watch.rows.count == 1, let id = watch.rows.first?.id else { throw Failure.registration }
      try check([])
      try write("普通照片")
      let chinese = try write("截屏2026-01-01 10.00.01")
      try await wait { received().contains { $0.lastPathComponent == chinese.lastPathComponent } }
      try check([chinese])

      watch.toggle(id, model: model)
      guard watch.rows.first?.paused == true else { throw Failure.pause }
      try write("Screenshot 2026-01-01 at 10.00.02")
      watch.toggle(id, model: model)
      try await wait { watch.rows.contains { $0.id == id && $0.ready && !$0.paused } }
      // A successful post-resume intake also proves that a paused watcher didn't just stay off.
      let english = try write("Screenshot 2026-01-01 at 10.00.03")
      try await wait { received().contains { $0.lastPathComponent == english.lastPathComponent } }
      try check([chinese, english])

      watch.remove(id)
      guard watch.rows.isEmpty else { throw Failure.removal }
      try write("截屏2026-01-01 10.00.04")
      try await Task.sleep(for: .milliseconds(900))
      try check([chinese, english])
      guard watch.rows.isEmpty, originals.count == 6,
        try fm.contentsOfDirectory(atPath: folder.path).count == originals.count
      else { throw Failure.originals }
      for (url, data) in originals {
        guard try Data(contentsOf: url) == data else { throw Failure.originals }
      }
      print(
        "watch sandbox=1 crossPage=1 focus=preserved old=skipped zh=1 en=1 ordinary=skipped paused=skipped removed=stopped originals=6"
      )
    }
  }
#endif
