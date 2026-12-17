#if PREVIEW_FIXTURES
  import AppKit

  @MainActor enum ShelfActionStudy {
    private enum Failure: Error {
      case rejected, files, paths, cancelled, duplicate, archive, conflict, sideEffect, original
    }

    @MainActor private final class Probe {
      var destination: URL?
      var choices: [ShelfAction] = []
      var feedback = ""
      var presented = false
    }

    private static func verifySharing(_ model: Model, files: [URL], stale: ShelfMenuRequest) throws {
      let service = NSSharingService(title: "样例", image: NSImage(size: NSSize(width: 8, height: 8)),
        alternateImage: nil, handler: {})
      var batches = [[URL]]()
      var lookups = 0
      func start(_ request: ShelfMenuRequest) {
        model.shareFiles(request, via: .mail, pending: false, lookup: { _ in
          lookups += 1
          return service
        }, perform: { _, urls in batches.append(urls) })
      }
      start(stale)
      guard lookups == 0, model.shelfSharing == nil else { throw Failure.sideEffect }
      let request = ShelfMenuRequest(model: model, origin: model.deck.selected,
        selection: Set(files), clicked: files[1])
      start(request)
      guard let first = model.shelfSharing else { throw Failure.rejected }
      first.sharingService(service, didFailToShareItems: files, error: CocoaError(.userCancelled))
      guard model.shelfSharing == nil, model.note == "已取消分享" else { throw Failure.cancelled }
      start(request)
      guard let second = model.shelfSharing else { throw Failure.rejected }
      first.sharingService(service, didShareItems: files)
      start(request)
      guard model.shelfSharing === second, service.delegate === second,
        lookups == 2, batches == [files, files] else { throw Failure.sideEffect }
      second.sharingService(service, didShareItems: files)
      guard model.shelfSharing == nil, model.note.contains("请检查是否送达") else { throw Failure.sideEffect }
      print("shelf-share sandbox=1 synthetic=1 stale=blocked ordered=2 cancel=verified late=ignored receipt=unconfirmed sent=0")
    }

    static func run() async throws {
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else { throw CocoaError(.fileReadNoPermission) }
      let fm = FileManager.default
      let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      try fm.createDirectory(at: root, withIntermediateDirectories: false)
      defer { try? fm.removeItem(at: root) }
      let output = root.appendingPathComponent("副本", isDirectory: true)
      try fm.createDirectory(at: output, withIntermediateDirectories: false)
      let files = ["first file.txt", "第二份.txt"].map { root.appendingPathComponent($0) }
      let payloads = [Data("first".utf8), Data("第二份原文".utf8)]
      for (file, bytes) in zip(files, payloads) { try bytes.write(to: file) }

      let model = Model()
      let page = model.deck.selected
      let revision = model.deck.fileRevision
      let board = NSPasteboard.withUniqueName()
      defer { board.releaseGlobally() }
      let probe = Probe()
      model.shelfActionRunner.services = .init(
        board: { board },
        reveal: { _ in probe.presented = true },
        preview: { _ in probe.presented = true },
        choose: { action in
          probe.choices.append(action)
          return probe.destination
        })

      func perform(_ action: ShelfAction, to destination: URL? = nil) async throws {
        probe.destination = destination
        probe.feedback = ""
        let accepted = model.runShelfAction(action, urls: files) { probe.feedback = $0 }
        guard accepted else { throw Failure.rejected }
        await model.shelfActionRunner.wait()
        guard !probe.presented, model.deck.selected == page, model.deck.pages.count == 1,
          model.deck.fileRevision == revision, model.shelf.urls.isEmpty
        else { throw Failure.sideEffect }
      }

      try await perform(.copy)
      guard try ShelfIntake.files(from: board) == files else { throw Failure.files }
      try await perform(.paths)
      guard board.string(forType: .string) == files.map(\.path).joined(separator: "\n")
      else { throw Failure.paths }
      let version = board.changeCount

      try await perform(.duplicate)
      guard probe.feedback == "已取消", try fm.contentsOfDirectory(atPath: output.path).isEmpty
      else { throw Failure.cancelled }
      try await perform(.duplicate, to: output)
      let copies = files.map { output.appendingPathComponent($0.lastPathComponent) }
      for (file, bytes) in zip(copies, payloads) {
        guard try Data(contentsOf: file) == bytes else { throw Failure.duplicate }
      }

      // A conflict on the second file must also prevent copying the first.
      try fm.removeItem(at: copies[0])
      let sentinel = Data("保留已有内容".utf8)
      try sentinel.write(to: copies[1])
      try await perform(.duplicate, to: output)
      let conflict = "存在重名或位置冲突，请换个位置或名称"
      guard probe.feedback == conflict, !fm.fileExists(atPath: copies[0].path),
        try Data(contentsOf: copies[1]) == sentinel
      else { throw Failure.conflict }

      try fm.removeItem(at: copies[1])
      let absent = root.appendingPathComponent("未创建")
      try fm.createSymbolicLink(at: copies[1], withDestinationURL: absent)
      try await perform(.duplicate, to: output)
      guard probe.feedback == conflict, !fm.fileExists(atPath: copies[0].path),
        try fm.destinationOfSymbolicLink(atPath: copies[1].path) == absent.path,
        !fm.fileExists(atPath: absent.path)
      else { throw Failure.conflict }
      let archive = root.appendingPathComponent("合并.zip")
      try fm.createSymbolicLink(at: archive, withDestinationURL: absent)
      try await perform(.zip, to: archive)
      guard probe.feedback == conflict,
        try fm.destinationOfSymbolicLink(atPath: archive.path) == absent.path,
        !fm.fileExists(atPath: absent.path)
      else { throw Failure.conflict }
      try fm.removeItem(at: archive)
      print("output sandbox=1 danglingCopy=blocked first=absent danglingZip=blocked target=absent")
      try await perform(.zip, to: archive)
      let data = try Data(contentsOf: archive)
      try ArchiveNames.inspect(data) { _, _ in throw Failure.archive }
      guard files.allSatisfy({ data.range(of: Data($0.lastPathComponent.utf8)) != nil })
      else { throw Failure.archive }
      try await perform(.zip, to: archive)
      guard probe.feedback == conflict, try Data(contentsOf: archive) == data
      else { throw Failure.conflict }
      guard probe.choices == [.duplicate, .duplicate, .duplicate, .duplicate, .zip, .zip, .zip],
        board.changeCount == version
      else { throw Failure.sideEffect }
      for (file, bytes) in zip(files, payloads) {
        guard try Data(contentsOf: file) == bytes else { throw Failure.original }
      }
      print(
        "actions sandbox=1 files=2 paths=2 duplicate=2 zip=2 cancel=1 collision=blocked shelf=unchanged originals=2"
      )

      let quick = root.appendingPathComponent("本次输出", isDirectory: true)
      try fm.createDirectory(at: quick, withIntermediateDirectories: false)
      let runner = model.shelfActionRunner
      guard runner.shortcut == nil else { throw Failure.sideEffect }
      runner.services.chooseCopy = { (quick, true) }
      guard model.runShelfAction(.duplicate, urls: [files[0]], feedback: { probe.feedback = $0 })
      else { throw Failure.rejected }
      await runner.wait()
      guard let shortcut = runner.shortcut,
        try Data(contentsOf: quick.appendingPathComponent(files[0].lastPathComponent)) == payloads[0]
      else { throw Failure.duplicate }
      runner.services.chooseCopy = { nil }
      guard model.runShelfAction(.duplicate, urls: [files[1]], outputID: shortcut.id,
        feedback: { probe.feedback = $0 }) else { throw Failure.rejected }
      await runner.wait()
      let secondCopy = quick.appendingPathComponent(files[1].lastPathComponent)
      guard try Data(contentsOf: secondCopy) == payloads[1] else { throw Failure.duplicate }
      try fm.moveItem(at: quick, to: root.appendingPathComponent("原位置"))
      try fm.createDirectory(at: quick, withIntermediateDirectories: false)
      guard model.runShelfAction(.duplicate, urls: [files[1]], outputID: shortcut.id,
        feedback: { probe.feedback = $0 }) else { throw Failure.rejected }
      await runner.wait()
      guard runner.shortcut == nil, !fm.fileExists(atPath: secondCopy.path),
        probe.feedback.contains("重新选择"), board.changeCount == version,
        model.deck.fileRevision == revision, model.shelf.urls.isEmpty
      else { throw Failure.sideEffect }
      print("copyShortcut sandbox=1 simulatedPicker=1 optIn=1 direct=1 replaced=blocked shelf=unchanged board=unchanged")

      model.shelf = Shelf(urls: files)
      let selection = model.shelfSelectionRevision
      guard let request = ShelfDestination(files, shelf: model.shelf),
        request.isCurrent(in: model, revision: selection) else { throw Failure.original }
      let preserved = root.appendingPathComponent("原件.txt")
      try fm.moveItem(at: files[0], to: preserved)
      try Data("replacement".utf8).write(to: files[0])
      guard fm.isReadableFile(atPath: files[0].path),
        !request.isCurrent(in: model, revision: selection) else { throw Failure.sideEffect }
      try fm.removeItem(at: files[0])
      try fm.moveItem(at: preserved, to: files[0])
      guard request.isCurrent(in: model, revision: selection) else { throw Failure.original }
      let menu = ShelfMenuRequest(model: model, origin: page, selection: Set(files))
      try model.deck.create()
      let secondPage = model.deck.selected
      try model.deck.select(page)
      guard !request.isCurrent(in: model, revision: selection),
        try Data(contentsOf: files[0]) == payloads[0] else { throw Failure.sideEffect }
      try verifySharing(model, files: files, stale: menu)
      try model.deck.select(secondPage)
      print("destination sandbox=1 replacement=blocked pageReturn=blocked original=verified sent=0")
      model.shelf = Shelf(urls: [files[0]])
      let changed = output.appendingPathComponent("已改名.txt")
      let dialogs = ShelfMoveDialogs(folder: { _ in output }, authorize: { _ in nil },
        confirm: { _, _, _ in changed.lastPathComponent })
      var received: URL?
      model.shelfActionRunner.relocate(files[0], on: model.deck.selected, model: model, moving: true,
        dialogs: dialogs) { received = $0 }
      await model.shelfActionRunner.wait()
      guard received == changed, model.deck.pages.allSatisfy({ $0.shelf.urls.first == changed }),
        model.shelf.missing.isEmpty, !fm.fileExists(atPath: files[0].path),
        try Data(contentsOf: changed) == payloads[0], board.changeCount == version,
        let reopened = try ShelfLink.make(changed).resolve(), reopened.url.path == changed.path
      else { throw Failure.original }
      print("relocate sandbox=1 runner=1 dialogs=simulated pages=2 content=verified bookmark=resolved")
    }
  }
#endif
