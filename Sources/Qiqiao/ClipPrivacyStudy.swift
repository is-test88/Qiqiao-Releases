#if PREVIEW_FIXTURES
  import AppKit

  @MainActor enum ClipPrivacyStudy {
    private enum Failure: Error {
      case write, timeout, baseline, exclude, leaked, remove, resumed
    }

    @MainActor private final class Source {
      var current: (String, String)?
      var reads = 0
    }

    static func verify() async throws {
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else { throw CocoaError(.fileReadNoPermission) }
      let suite = "local.qiqiao.sandboxprobe.clip." + UUID().uuidString
      guard let defaults = UserDefaults(suiteName: suite) else {
        throw CocoaError(.fileReadUnknown)
      }
      defer { defaults.removePersistentDomain(forName: suite) }

      let board = NSPasteboard.withUniqueName()
      defer { board.releaseGlobally() }
      let model = Model(clipDefaults: defaults)
      let source = Source()
      model.startWatching(board) {
        source.reads += 1
        return source.current
      }
      defer { model.record(false) }

      // Wait for the watcher to process each change, even when history must stay unchanged.
      func copy(_ text: String, from id: String?) async throws {
        source.current = id.map { ($0, "测试来源") }
        let before = source.reads
        guard Clip.writePlain(text, to: board) != nil else { throw Failure.write }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while source.reads == before {
          guard ContinuousClock.now < deadline else { throw Failure.timeout }
          try await Task.sleep(for: .milliseconds(10))
        }
      }

      let app = "local.qiqiao.synthetic"
      try await copy("before", from: app)
      guard let original = model.history.entries.first, original.plainText == "before"
      else { throw Failure.baseline }
      guard model.exclusions.add(app),
        ShelfExclusions(defaults: defaults, clipboard: true).identifiers == [app],
        ShelfExclusions(defaults: defaults).identifiers.isEmpty
      else { throw Failure.exclude }
      try await copy("excluded", from: app.uppercased())
      try await copy("unknown", from: nil)
      guard model.history.entries.map(\.id) == [original.id] else { throw Failure.leaked }

      model.exclusions.remove(app)
      guard model.exclusions.identifiers.isEmpty,
        ShelfExclusions(defaults: defaults, clipboard: true).identifiers.isEmpty
      else { throw Failure.remove }
      try await copy("builtin", from: "com.apple.Passwords")
      guard model.history.entries.map(\.id) == [original.id] else { throw Failure.leaked }
      try await copy("after", from: app)
      guard model.history.entries.map(\.plainText) == ["after", "before"],
        model.history.entries.last?.id == original.id
      else { throw Failure.resumed }
      print(
        "clip-privacy sandbox=1 privateBoard=1 excluded=blocked unknown=blocked builtin=blocked removed=recorded history=preserved"
      )
    }
  }
#endif
