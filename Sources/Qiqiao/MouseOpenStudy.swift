#if PREVIEW_FIXTURES
  import Darwin
  import Foundation

  @MainActor enum MouseOpenStudy {
    static func run(_ defaults: UserDefaults, stage: String) throws {
      let args = CommandLine.arguments
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe",
        args.count == 4, args[1] == "--wheel-roundtrip", args[3] == stage,
        let id = UUID(uuidString: args[2])?.uuidString
      else { throw CocoaError(.fileReadNoPermission) }

      let suite = "local.qiqiao.sandboxprobe.mouse-open." + id
      guard let prefs = UserDefaults(suiteName: suite) else { throw CocoaError(.fileReadUnknown) }
      let key = MouseButtonStore.key
      let unchanged = defaults.data(forKey: key)
      let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("mouse-open-" + id, isDirectory: true)
      let file = folder.appendingPathComponent("sample.txt")
      let original = Data("original-\(id)".utf8)
      let replacement = Data("replaced-\(id)".utf8)
      let failure = CocoaError(.fileReadCorruptFile)

      // Bind cleanup to the exact private directory and file created by this run.
      func identity(_ url: URL, directory: Bool) throws -> String {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_uid == geteuid(),
          info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
          directory ? info.st_mode & 0o077 == 0 : info.st_nlink == 1
        else { throw failure }
        let birth = info.st_birthtimespec
        return "\(info.st_dev)-\(info.st_ino)-\(birth.tv_sec)-\(birth.tv_nsec)"
      }

      func verify(_ bytes: Data) throws {
        guard try identity(folder, directory: true) == prefs.string(forKey: "folder"),
          try identity(file, directory: false) == prefs.string(forKey: "file"),
          try Data(contentsOf: file) == bytes
        else { throw failure }
      }

      switch stage {
      case "write":
        guard prefs.object(forKey: key) == nil, mkdir(folder.path, 0o700) == 0 else {
          throw failure
        }
        prefs.set(try identity(folder, directory: true), forKey: "folder")
        try original.write(to: file, options: .withoutOverwriting)
        prefs.set(try identity(file, directory: false), forKey: "file")
        let target = try MouseOpenTarget.capture(file, kind: .document)
        var rules = MouseButtonRules()
        try rules.set(.open(target), button: 2, app: nil)
        try MouseButtonStore.save(rules, to: prefs)
      case "read":
        try verify(original)
        let rules = try MouseButtonStore.load(prefs)
        guard rules.count == 1, case .open(let target)? = rules.binding(2, app: nil) else {
          throw failure
        }
        do {
          let access = try target.resolve()
          try withExtendedLifetime(access) {
            guard access.url.resolvingSymlinksInPath().path == file.resolvingSymlinksInPath().path,
              try Data(contentsOf: access.url) == original
            else { throw failure }
          }
        }
        try verify(original)
        try replacement.write(to: file, options: .atomic)
        let next = try identity(file, directory: false)
        guard next != prefs.string(forKey: "file"), (try? target.resolve()) == nil else {
          throw failure
        }
        prefs.set(next, forKey: "file")
        // Exercise a pre-open document independent of the current encoder.
        let legacy = #"{"entries":[{"binding":{"system":{}},"button":2}],"version":1}"#
        prefs.set(Data(legacy.utf8), forKey: key)
      case "damaged":
        let legacy = try MouseButtonStore.load(prefs)
        guard legacy.count == 1, legacy.binding(2, app: nil) == .system else { throw failure }
        try verify(replacement)
        guard unlink(file.path) == 0,
          try identity(folder, directory: true) == prefs.string(forKey: "folder"),
          rmdir(folder.path) == 0
        else { throw failure }
        try MouseButtonStore.clear(prefs)
        prefs.removePersistentDomain(forName: suite)
      case "clean":
        var info = stat()
        guard lstat(folder.path, &info) == -1, errno == ENOENT,
          prefs.object(forKey: key) == nil, prefs.object(forKey: "file") == nil,
          prefs.object(forKey: "folder") == nil, try MouseButtonStore.load(prefs).isEmpty
        else { throw failure }
      default: throw CocoaError(.fileReadUnsupportedScheme)
      }
      guard defaults.data(forKey: key) == unchanged else { throw failure }
      print("mouse-open sandbox=1 stage=\(stage) launched=0")
    }
  }
#endif
