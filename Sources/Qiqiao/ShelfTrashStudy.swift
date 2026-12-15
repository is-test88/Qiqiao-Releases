#if PREVIEW_FIXTURES
  import Foundation

  enum ShelfTrashStudy {
    private enum Failure: Error { case sandbox, unexpectedPath, rename, collision, restore, cleanup }

    static func run() throws {
      guard Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe", AppEnvironment.sandboxed
      else { throw Failure.sandbox }
      let fm = FileManager.default
      let root = fm.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
      try fm.createDirectory(at: root, withIntermediateDirectories: false)
      do {
        try exercise(in: root)
      } catch {
        try fm.removeItem(at: root)
        throw error
      }
      try fm.removeItem(at: root)
      guard !fm.fileExists(atPath: root.path) else { throw Failure.cleanup }
      print(
        "shelf-trash sandbox=1 simulated=1 systemTrash=untested renamed=1 conflict=blocked undo=verified cleanup=1"
      )
    }

    private static func exercise(in root: URL) throws {
      let fm = FileManager.default
      let original = root.appendingPathComponent("source", isDirectory: true)
      let simulated = root.appendingPathComponent("simulated", isDirectory: true)
      for folder in [original, simulated] {
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
      }
      let source = original.appendingPathComponent("合成样本.txt")
      let existing = simulated.appendingPathComponent(source.lastPathComponent)
      let renamed = simulated.appendingPathComponent("合成样本 2.txt")
      let retained = original.appendingPathComponent("同名副本.txt")
      let payload = Data("七巧 🍊".utf8)
      let prior = Data("已有样本".utf8)
      let conflict = Data("新建样本".utf8)
      try payload.write(to: source, options: .withoutOverwriting)
      try prior.write(to: existing, options: .withoutOverwriting)

      // Inject a move into our fixture directory, including the name actually chosen on collision.
      let receipt = try ShelfTrash(source).perform(using: { url in
        guard url.path == source.path else { throw Failure.unexpectedPath }
        try FileManager.default.moveItem(at: source, to: renamed)
        return renamed
      })
      guard receipt.source.path == source.path, receipt.trashed.path == renamed.path,
        !fm.fileExists(atPath: source.path), try Data(contentsOf: renamed) == payload,
        try Data(contentsOf: existing) == prior
      else { throw Failure.rename }

      try conflict.write(to: source, options: .withoutOverwriting)
      do {
        try receipt.restore()
        throw Failure.collision
      } catch ShelfRelocation.Failure.occupied {}
      guard try Data(contentsOf: source) == conflict,
        try Data(contentsOf: renamed) == payload, try Data(contentsOf: existing) == prior
      else { throw Failure.collision }
      try fm.moveItem(at: source, to: retained)
      try receipt.restore()
      guard !fm.fileExists(atPath: renamed.path), try Data(contentsOf: source) == payload,
        try Data(contentsOf: existing) == prior, try Data(contentsOf: retained) == conflict
      else { throw Failure.restore }
    }
  }
#endif
