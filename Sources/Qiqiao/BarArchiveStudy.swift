#if PREVIEW_FIXTURES
  import CryptoKit
  import Foundation

  @MainActor enum BarArchiveStudy {
    private enum Stage: String {
      case write, read, damaged, erase, clean, discard
    }

    static func run() async {
      let args = CommandLine.arguments
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe",
        args.count == 4, args[1] == "--bar-roundtrip", let id = UUID(uuidString: args[2]),
        let stage = Stage(rawValue: args[3])
      else { exit(64) }
      do {
        try await verify(stage, id: id)
        print("bar archive sandbox=1 stage=\(stage.rawValue) syntheticKey=1")
        exit(0)
      } catch {
        print("bar archive failed stage=\(stage.rawValue)")
        exit(65)
      }
    }

    private static func fixture() -> BarProfiles {
      var profiles = BarProfiles()
      profiles.add(name: "空方案", rules: BarRules())
      let selected = profiles.add(
        name: "专注模式",
        rules: BarRules([
          "arrOfNormalHidden": ["写作 >>> org.example.writer"],
          "arrOfForEverHidden": ["私密 >>> org.example.private"],
          "arrOfAlwaysDisplay": ["私密 >>> org.example.private", "时钟 >>> org.example.clock"],
        ]))
      profiles.add(
        name: "演示模式", rules: BarRules(["arrOfAlwaysDisplay": ["写作 >>> org.example.writer"]]))
      profiles.select(selected.id)
      return profiles
    }

    private static func verify(_ stage: Stage, id: UUID) async throws {
      let fm = FileManager.default
      let root = fm.temporaryDirectory.appendingPathComponent("bar-study-" + id.uuidString)
      let marker = root.appendingPathComponent("fixture")
      let token = Data(id.uuidString.utf8)
      if stage == .write {
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        try token.write(to: marker, options: .withoutOverwriting)
      }
      guard
        try fm.attributesOfItem(atPath: root.path)[.type] as? FileAttributeType == .typeDirectory,
        try Data(contentsOf: marker) == token
      else { throw CocoaError(.fileReadNoPermission) }
      if stage == .discard {
        try fm.removeItem(at: root)
        return
      }

      let primary = root.appendingPathComponent("primary")
      let damaged = root.appendingPathComponent("damaged")
      let file = primary.appendingPathComponent("bar-profiles.v1")
      let badFile = damaged.appendingPathComponent(file.lastPathComponent)
      let digest = root.appendingPathComponent("digest")
      let key = SymmetricKey(data: Data(repeating: 0x71, count: 32))
      let store = BarArchiveStore(directory: primary, testKey: key)
      let broken = BarArchiveStore(directory: damaged, testKey: key)
      let sample = fixture()
      switch stage {
      case .write:
        guard try await store.load() == nil else { throw CocoaError(.fileReadCorruptFile) }
        let plain = try sample.archiveData()
        let decoded = try BarProfiles.restore(plain)
        guard decoded.profiles == sample.profiles, decoded.selected == sample.selected else {
          throw CocoaError(.fileReadCorruptFile)
        }
        try await store.save(plain)
        let sealed = try Data(contentsOf: file)
        guard !sealed.isEmpty, !sealed.contains(plain),
          !sealed.contains(Data("org.example.private".utf8))
        else { throw CocoaError(.fileWriteUnknown) }
        try Data(SHA256.hash(data: plain)).write(to: digest, options: .withoutOverwriting)
      case .read:
        guard let plain = try await store.load(),
          try Data(contentsOf: digest) == Data(SHA256.hash(data: plain))
        else { throw CocoaError(.fileReadCorruptFile) }
        let restored = try BarProfiles.restore(plain)
        guard restored.profiles.map(\.name) == sample.profiles.map(\.name),
          restored.profiles.map(\.rules) == sample.profiles.map(\.rules),
          restored.selected == restored.profiles[1],
          restored.selected?.rules.section("org.example.private") == .privateItems
        else { throw CocoaError(.fileReadCorruptFile) }
        let wrongKey = BarArchiveStore(
          directory: primary, testKey: SymmetricKey(data: Data(repeating: 0x72, count: 32)))
        do {
          _ = try await wrongKey.load()
          throw CocoaError(.fileReadCorruptFile)
        } catch StoreError.damaged {}
        // Corrupt a separate archive so the original can still exercise normal erase.
        guard try await broken.load() == nil else { throw CocoaError(.fileReadCorruptFile) }
        try await broken.save(plain)
        var bytes = try Data(contentsOf: badFile)
        guard !bytes.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: badFile, options: .atomic)
      case .damaged:
        let before = try Data(contentsOf: badFile)
        do {
          _ = try await broken.load()
          throw CocoaError(.fileReadCorruptFile)
        } catch StoreError.damaged {}
        var replacement = sample
        replacement.select(sample.profiles[0].id)
        let valid = try replacement.archiveData()
        do {
          try await broken.save(valid)
          throw CocoaError(.fileWriteUnknown)
        } catch StoreError.changed {}
        guard try Data(contentsOf: badFile) == before else { throw CocoaError(.fileWriteUnknown) }
      case .erase:
        guard let plain = try await store.load(),
          try Data(contentsOf: digest) == Data(SHA256.hash(data: plain))
        else { throw CocoaError(.fileReadCorruptFile) }
        try await store.erase()
      case .clean:
        guard try await store.load() == nil, !fm.fileExists(atPath: file.path) else {
          throw CocoaError(.fileWriteUnknown)
        }
        try fm.removeItem(at: root)
      case .discard: break
      }
    }
  }
#endif
