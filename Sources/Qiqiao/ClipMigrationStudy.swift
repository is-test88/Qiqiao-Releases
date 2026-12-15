#if PREVIEW_FIXTURES
  import AppKit

  enum ClipMigrationStudy {
    private enum Failure: Error { case sample, file, password, merge, duplicate, attachment, cleanup }

    @MainActor static func verify() async throws {
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else { throw CocoaError(.fileReadNoPermission) }
      guard let color = Clip.nativeColorPart(Data([19, 95, 147, 128])),
        let bitmap = NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 1, bitsPerSample: 8,
          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
          bytesPerRow: 0, bitsPerPixel: 0)
      else { throw Failure.sample }
      bitmap.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: 0, y: 0)
      bitmap.setColor(NSColor(deviceRed: 0, green: 1, blue: 0, alpha: 1), atX: 1, y: 0)
      guard let png = bitmap.representation(using: .png, properties: [:]) else { throw Failure.sample }
      func clip(_ title: String, _ part: Clip.Part) -> Clip {
        Clip(parts: [part], title: title, source: "迁移样例", size: part.values.reduce(0) { $0 + $1.count })
      }
      let board = ClipBoard(name: "测试素材", tint: .mint)
      let swatch = clip("#135F9380", color)
      let image = clip("图片", [NSPasteboard.PasteboardType.png.rawValue: png])
      let text = "七巧迁移样本 🍊\n第二行"
      let note = clip(text, [NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)])
      var history = History(entries: [swatch, image, note], boards: [board])
      guard history.file(swatch, in: board.id), history.file(image, in: board.id)
      else { throw Failure.sample }
      let restored = try await roundTrip(history)
      guard let decoded = NSBitmapImageRep(data: restored), decoded.pixelsWide == 2,
        decoded.pixelsHigh == 1, decoded.samplesPerPixel == 4, decoded.bitsPerSample == 8
      else { throw Failure.merge }
      var rgba = [Int](repeating: 0, count: 4)
      decoded.getPixel(&rgba, atX: 0, y: 0)
      guard rgba == [255, 0, 0, 255] else { throw Failure.merge }
      decoded.getPixel(&rgba, atX: 1, y: 0)
      guard rgba == [0, 255, 0, 255] else { throw Failure.merge }
      print(
        "clip-migration sandbox=1 temporary=1 encrypted=1 text=1 nativeColor=1 png=1 pixels=2 boards=1 duplicates=3 wrongPassword=blocked cleanup=1"
      )
      try await attachmentRoundTrip()
      print(
        "clip-attachments sandbox=1 temporary=1 encrypted=v2 files=1 relinked=1 content=verified original=preserved cleanup=1"
      )
    }

    @concurrent private static func attachmentRoundTrip() async throws {
      let fm = FileManager.default
      let root = fm.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
      try fm.createDirectory(at: root, withIntermediateDirectories: false)
      defer { if fm.fileExists(atPath: root.path) { try? fm.removeItem(at: root) } }

      let original = root.appendingPathComponent("附件 样本.txt")
      let payload = Data(UUID().uuidString.utf8)
      try payload.write(to: original, options: .withoutOverwriting)
      let reference = Data(original.absoluteString.utf8)
      let item = Clip(
        parts: [[NSPasteboard.PasteboardType.fileURL.rawValue: reference]],
        title: original.lastPathComponent, source: "迁移样例", size: reference.count)
      var archive = try ClipArchive.snapshot(History(entries: [item]), boardID: nil)
      archive.attachments = try ClipAttachmentCapture.capture(archive, selected: [original])
      let password = UUID().uuidString
      let package = root.appendingPathComponent("attachments.qqclip")
      let sealed = try ClipArchiveCipher.seal(archive, password: password)
      try ClipArchiveFile.write(sealed, to: package)
      let bytes = try ClipArchiveFile.read(package)
      guard bytes == sealed, bytes.starts(with: Data("QQCLIP".utf8) + Data([0, 2]))
      else { throw Failure.attachment }
      let opened = try ClipArchiveCipher.open(bytes, password: password)
      guard let assets = opened.attachments, assets.count == 1,
        assets.first?.reference == reference, assets.first?.bytes == payload
      else { throw Failure.attachment }
      let merged = try ClipMerge(opened, into: History())
      let restore = try ClipAttachmentRestore(assets, parent: root)
      try restore.publish()
      let relinked = try merged.result.relinkingImportedFiles(restore.destinations, after: 0)
      guard merged.files == 1, relinked.entries.count == 1, let clip = relinked.entries.first,
        clip.id == item.id, let target = restore.destinations[reference],
        let url = ClipFiles(clip).entries.first?.url, url.path == target.path,
        target.path != original.path,
        target.deletingLastPathComponent().path == restore.folder.path,
        try Data(contentsOf: target) == payload, try Data(contentsOf: original) == payload
      else { throw Failure.attachment }
      try fm.removeItem(at: root)
      guard !fm.fileExists(atPath: root.path) else { throw Failure.cleanup }
    }

    @concurrent private static func roundTrip(_ history: History) async throws -> Data {
      let fm = FileManager.default
      let root = fm.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
      try fm.createDirectory(at: root, withIntermediateDirectories: false)
      defer { if fm.fileExists(atPath: root.path) { try? fm.removeItem(at: root) } }
      let url = root.appendingPathComponent("fixture.qqclip")
      let password = UUID().uuidString
      let snapshot = try ClipArchive.snapshot(history, boardID: nil)
      let sealed = try ClipArchiveCipher.seal(snapshot, password: password)
      try ClipArchiveFile.write(sealed, to: url)
      let bytes = try ClipArchiveFile.read(url)
      guard bytes == sealed else { throw Failure.file }
      guard (try? ClipArchiveCipher.open(bytes, password: password + "!")) == nil
      else { throw Failure.password }
      let archive = try ClipArchiveCipher.open(bytes, password: password)
      let first = try ClipMerge(archive, into: History())
      guard first.added == 3, first.newBoards == 1, first.conflicts == 0,
        first.duplicates == 0, first.files == 0, first.expired == 0
      else { throw Failure.merge }
      let again = try ClipMerge(archive, into: first.result)
      guard again.added == 0, again.newBoards == 0, again.duplicates == 3,
        again.conflicts == 0, again.expired == 0
      else { throw Failure.duplicate }
      for result in [first.result, again.result] {
        guard result.boards == history.boards, result.entries.count == history.entries.count
        else { throw Failure.merge }
        for (a, b) in zip(history.entries, result.entries) {
          guard a.id == b.id, a.created == b.created, a.parts == b.parts,
            a.title == b.title, a.source == b.source, a.size == b.size,
            a.pinned == b.pinned, a.boardID == b.boardID
          else { throw Failure.merge }
        }
      }
      guard let png = first.result.entries[1].parts.first?[NSPasteboard.PasteboardType.png.rawValue]
      else { throw Failure.merge }
      try fm.removeItem(at: root)
      guard !fm.fileExists(atPath: root.path) else { throw Failure.cleanup }
      return png
    }
  }
#endif
