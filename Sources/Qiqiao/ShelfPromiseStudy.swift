#if PREVIEW_FIXTURES
  import AppKit
  import Synchronization

  @MainActor enum ShelfPromiseStudy {
    private enum Failure: Error {
      case metadata, paste, rejected, focus, file, storage, cleanup, timing
    }

    private final class Writer: NSObject, NSFilePromiseProviderDelegate {
      let bytes = Data("七巧临时交付".utf8)

      func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String
      ) -> String {
        "交付.txt"
      }

      nonisolated func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
      ) {
        do {
          try bytes.write(to: url, options: .withoutOverwriting)
          completionHandler(nil)
        } catch {
          completionHandler(error)
        }
      }
    }

    static func run() async throws {
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else { throw CocoaError(.fileReadNoPermission) }
      let board = NSPasteboard.withUniqueName()
      let writer = Writer()
      let provider = NSFilePromiseProvider(fileType: "public.plain-text", delegate: writer)
      defer {
        board.releaseGlobally()
        withExtendedLifetime((provider, writer)) {}
      }
      board.clearContents()
      guard board.writeObjects([provider]) else { throw Failure.metadata }
      let batch = try ShelfContentBoard.capture(board)
      guard batch.promises.count == 1, let receivers = batch.promises.first?.receivers,
        receivers.count == 1, receivers[0].fileTypes == [provider.fileType],
        try await batch.decode() == [.promise(0)]
      else { throw Failure.metadata }
      let type = receivers[0].fileTypes[0]
      let model = Model()
      let target = model.deck.selected
      let version = board.changeCount
      guard !model.pasteFiles(from: board, to: .new), model.contentTask == nil,
        model.deck.pages.count == 1, model.shelf.urls.isEmpty, board.changeCount == version
      else { throw Failure.paste }
      try model.deck.create()
      let focus = model.deck.selected

      // AppKit raises an exception if receivePromisedFiles runs outside a drag operation.
      // Exercise the real delegate and destination, simulating only the receiver callback.
      let name = writer.filePromiseProvider(provider, fileNameForType: type)
      let source: ShelfPromiseReader.Source = { destination, queue, reader in
        let url = destination.appendingPathComponent(name)
        writer.filePromiseProvider(provider, writePromiseTo: url) { error in
          queue.addOperation { reader(url, error) }
        }
        return [name]
      }
      try start(source, model: model, target: target)
      await model.contentTask?.value
      guard model.deck.selected == focus, model.shelf.urls.isEmpty, target != focus
      else { throw Failure.focus }
      try model.deck.select(target)
      guard model.shelf.urls.count == 1, let url = model.shelf.urls.first,
        url.lastPathComponent == name, model.shelf.accesses[url]?.isPromised == true,
        try Data(contentsOf: url) == writer.bytes
      else { throw Failure.file }
      let saved = model.deck.snapshotForStorage(includingContent: true)
      guard saved.files.isEmpty, saved.accesses.isEmpty, saved.missing.isEmpty,
        saved.layout?.files.isEmpty == true
      else { throw Failure.storage }
      model.remove(url)
      let deadline = ContinuousClock.now.advanced(by: .seconds(2))
      while FileManager.default.fileExists(atPath: url.path) {
        guard ContinuousClock.now < deadline else { throw Failure.cleanup }
        try await Task.sleep(for: .milliseconds(25))
      }
      print(
        "promise sandbox=1 provider=real receiverMetadata=real delivery=simulated paste=blocked focus=preserved storage=excluded cleanup=1"
      )
      for late in [false, true] {
        let folder = try await verifyDeadline(late: late)
        let limit = ContinuousClock.now.advanced(by: .seconds(2))
        while FileManager.default.fileExists(atPath: folder.path) {
          guard ContinuousClock.now < limit else { throw Failure.cleanup }
          try await Task.sleep(for: .milliseconds(25))
        }
      }
      print(
        "promise-deadline sandbox=1 source=simulated clock=injected consumer=delayed onTime=verified late=timeout cleanup=1"
      )
    }

    private final class DeliveryClock: Sendable {
      let instant = Mutex(ContinuousClock.now)
      func expire() { instant.withLock { $0 = $0.advanced(by: .seconds(2)) } }
    }

    private static func verifyDeadline(late: Bool) async throws -> URL {
      let directory = try ShelfPromiseDirectory()
      let url = directory.url.appendingPathComponent("交付时序.txt")
      let payload = Data("临时交付时序样本".utf8)
      try payload.write(to: url, options: .withoutOverwriting)
      let clock = DeliveryClock()
      let source: ShelfPromiseReader.Source = { _, _, reader in
        if late { clock.expire() }
        reader(url, nil)
        return [url.lastPathComponent]
      }
      var progress = [Int]()
      let task = try ShelfPromiseReader.start(
        [source], in: directory, timeout: .seconds(1),
        now: { clock.instant.withLock { $0 } }
      ) { progress.append($0) }
      // No suspension between start and expiry: the main actor cannot consume
      // the queued callback until the simulated delivery deadline has passed.
      if !late { clock.expire() }
      do {
        let groups = try await task.value
        guard !late, groups == [[url]], progress == [1], try Data(contentsOf: url) == payload
        else { throw Failure.timing }
      } catch ShelfPromiseReader.Failure.timeout {
        guard late, progress.isEmpty else { throw Failure.timing }
      }
      return directory.url
    }

    // Keep the directory lease out of the scope that verifies its release.
    private static func start(
      _ source: @escaping ShelfPromiseReader.Source, model: Model, target: UUID
    ) throws {
      let directory = try ShelfPromiseDirectory()
      let task = try ShelfPromiseReader.start([source], in: directory, progress: { _ in })
      guard
        model.acceptPromises(
          in: directory, task: task, inputs: [.promise(0)], to: .page(target), activate: false)
      else {
        task.cancel()
        throw Failure.rejected
      }
    }
  }
#endif
