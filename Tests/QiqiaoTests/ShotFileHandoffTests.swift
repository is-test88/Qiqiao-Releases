import AppKit
import Synchronization
import Testing
@testable import Qiqiao

@MainActor @Suite(.serialized)
struct ShotFileHandoffTests {
  @MainActor private final class Sample {
    let root: URL
    let pool: ShelfPromiseDirectory.Pool
    let urls: [URL]
    let bytes: [Data]
    let handle = ShelfDrag.Handle()
    var results: [NSDragOperation] = []

    init(count: Int = 1) throws {
      _ = NSApplication.shared
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
      self.root = root
      pool = ShelfPromiseDirectory.Pool(in: root)
      var files: [URL] = [], values: [Data] = []
      for index in 1...count {
        let context = try #require(CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.clear(CGRect(x: 0, y: 0, width: 80, height: 40))
        context.setFillColor(red: CGFloat(index) / 5, green: 0.4, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        let data = try Flatten.encodePNG(#require(context.makeImage()))
        let directory = try ShelfPromiseDirectory(pool: pool)
        let file = try directory.writeIntentCopy(name: "sample.png", data: data)
        handle.accesses[file] = try ShelfAccess.capture(file, in: directory)
        files.append(file)
        values.append(data)
      }
      urls = files
      bytes = values
      handle.urls = files
      handle.promisedReadGrace = .seconds(4)
      handle.onDrag = { [weak self] began, operation in
        if !began { self?.results.append(operation) }
      }
    }

    func clean() {
      pool.cleanSession()
      try? FileManager.default.removeItem(at: root)
    }
  }

  // NSFilePromiseReceiver.receivePromisedFiles requires a real AppKit drag.
  // Exercise the provider itself, targeting only this test's own directory.
  private func name(_ item: ShotFileItem) throws -> String {
    let provider = item.provider
    return try #require(provider.delegate).filePromiseProvider(provider, fileNameForType: provider.fileType)
  }

  private func write(_ item: ShotFileItem, to url: URL) throws -> Bool {
    try write(item.provider, to: url)
  }

  private func write(_ provider: NSFilePromiseProvider, to url: URL) throws -> Bool {
    let delegate = try #require(provider.delegate)
    let results = Mutex([Bool]())
    delegate.filePromiseProvider(provider, writePromiseTo: url) { error in
      results.withLock { $0.append(error == nil) }
    }
    let replies = results.withLock { $0 }
    try #require(replies.count == 1)
    return replies[0]
  }

  // Capture the nonisolated delegate method for AppKit's own operation
  // queue. The worker never reads or mutates the provider's UI properties.
  private final class HeldReceiver: @unchecked Sendable {
    private let provider: NSFilePromiseProvider
    private let delegate: any NSFilePromiseProviderDelegate
    private let hold = DispatchSemaphore(value: 0)
    private let outcome = Mutex<Bool?>(nil)
    var received: Bool? { outcome.withLock { $0 } }

    @MainActor init(_ item: ShotFileItem) throws {
      provider = item.provider
      delegate = try #require(item.provider.delegate)
    }

    // File Coordination dispatches the ObjC selector from a worker. A
    // main-actor call in this test would miss the executor trap in AppKit.
    func requestQueue() -> OperationQueue? {
      let selector = #selector(NSFilePromiseProviderDelegate.operationQueue(for:))
      return (delegate as? NSObject)?.perform(selector, with: provider)?.takeUnretainedValue() as? OperationQueue
    }

    func write(to target: URL) {
      delegate.filePromiseProvider(provider, writePromiseTo: target) { [self] error in
        outcome.withLock { $0 = error == nil }
        _ = hold.wait(timeout: .now() + 5)
      }
    }

    func release() { hold.signal() }
  }

  @Test(arguments: ["initial", "late", "lateOccupied"])
  func quitWaitsForTheActualWriteCallbackEvenAfterInlineDelivery(mode: String) async throws {
    let sample = try Sample()
    defer { sample.clean() }
    let suite = "qiqiao.test.promise-quit.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let host = Qiqiao.Host(model: Model(clipDefaults: defaults, menuDefaults: defaults))
    host.presentQuitAlert = { _ in
      Issue.record("隔离样本已从暂存架移除，退出只需等候文件回调")
      return .alertFirstButtonReturn
    }
    let item = try #require(try sample.handle.prepareWriters().first as? ShotFileItem)
    let late = mode != "initial"
    let occupied = mode == "lateOccupied"
    let target = sample.root.appendingPathComponent("received.png")
    if occupied { try Data([42]).write(to: target) }
    sample.handle.begin(30)
    if late { #expect(item.pasteboardPropertyList(forType: .png) as? Data == sample.bytes[0]) }
    sample.handle.end(30, operation: .copy)
    if late {
      await ShotFileHandoff.drain()
      sample.handle.urls = []
      sample.handle.accesses = [:]
      sample.pool.cleanSession()
      #expect(sample.results == [.copy])
    }
    let receiver = try HeldReceiver(item)
    let requested = await Task.detached { receiver.requestQueue() }.value
    let queue = try #require(requested)
    #expect(ShotFileHandoff.pending)
    defer { receiver.release() }
    var replies: [Bool] = []
    let reply = host.prepareForTermination { replies.append($0) }
    #expect(reply == .terminateLater)
    await Task.yield()
    #expect(replies.isEmpty && ShotFileHandoff.pending)
    queue.addOperation { receiver.write(to: target) }
    let deadline = ContinuousClock.now + .seconds(3)
    while receiver.received == nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(receiver.received == !occupied)
    #expect(ShotFileHandoff.pending)
    await Task.yield()
    let duplicate = sample.root.appendingPathComponent("duplicate.png")
    #expect(try !write(item, to: duplicate))
    #expect(!FileManager.default.fileExists(atPath: duplicate.path))
    #expect(replies.isEmpty && ShotFileHandoff.pending)
    receiver.release()
    let exitDeadline = ContinuousClock.now + .seconds(3)
    while replies.isEmpty, ContinuousClock.now < exitDeadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(replies == [true] && !ShotFileHandoff.pending)
    #expect(sample.results == [.copy])
    #expect(try Data(contentsOf: target) == (occupied ? Data([42]) : sample.bytes[0]))
  }

  @Test func unstartedLateRequestCannotHoldExitIndefinitely() async throws {
    let sample = try Sample()
    defer { sample.clean() }
    sample.handle.promisedReadGrace = .milliseconds(70)
    let item = try #require(try sample.handle.prepareWriters().first as? ShotFileItem)
    sample.handle.begin(40)
    #expect(item.pasteboardPropertyList(forType: .png) as? Data == sample.bytes[0])
    sample.handle.end(40, operation: .copy)
    await ShotFileHandoff.drain()
    let receiver = try HeldReceiver(item)
    _ = try #require(receiver.requestQueue())
    _ = try #require(receiver.requestQueue())
    #expect(ShotFileHandoff.pending)
    let limit = ContinuousClock.now + .seconds(2)
    while ShotFileHandoff.pending && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
    #expect(!ShotFileHandoff.pending)
    #expect(try !write(item, to: sample.root.appendingPathComponent("expired.png")))
  }

  @Test func timeoutPreservesAlreadyReadPNGWhileAnotherWriteIsInProgress() async throws {
    let sample = try Sample(count: 2)
    defer { sample.clean() }
    sample.handle.promisedReadGrace = .milliseconds(70)
    let items = try #require(try sample.handle.prepareWriters() as? [ShotFileItem])
    let receiver = try HeldReceiver(items[1])
    defer { receiver.release() }
    let queue = try #require(receiver.requestQueue())
    let destination = sample.root.appendingPathComponent("held.png")
    sample.handle.begin(41)
    #expect(items[0].pasteboardPropertyList(forType: .png) as? Data == sample.bytes[0])
    queue.addOperation { receiver.write(to: destination) }
    let limit = ContinuousClock.now + .seconds(3)
    while receiver.received == nil && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
    try #require(receiver.received == true)
    sample.handle.end(41, operation: .copy)
    try await Task.sleep(for: .milliseconds(180))
    #expect(sample.results.isEmpty && ShotFileHandoff.pending)
    receiver.release()
    await ShotFileHandoff.drain()
    #expect(sample.results == [.copy])
    #expect(try Data(contentsOf: destination) == sample.bytes[1])
  }

  @Test func mixedExternalPNGOnlyReceiverCannotRemoveAnUnconfirmedFile() async throws {
    let sample = try Sample()
    defer { sample.clean() }
    let ordinary = sample.root.appendingPathComponent("另一个文件.txt")
    try Data("保留".utf8).write(to: ordinary)
    sample.handle.urls.append(ordinary)
    let item = try #require(try sample.handle.prepareWriters().first as? ShotFileItem)
    sample.handle.begin(42)
    #expect(item.pasteboardPropertyList(forType: .png) as? Data == sample.bytes[0])
    sample.handle.end(42, operation: .copy)
    await ShotFileHandoff.drain()
    #expect(sample.results == [.generic])
  }

  @Test func orderedPromisesOutliveBatchAndDrainBeforeExitCleanup() async throws {
    let sample = try Sample(count: 4)
    defer { sample.clean() }
    let indices = [2, 3, 1, 0]
    let handle = sample.handle
    handle.urls = indices.map { sample.urls[$0] }
    let items = try #require(try handle.prepareWriters() as? [ShotFileItem])
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try #require(board.writeObjects(items))
    let receivers = try #require(board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver])
    #expect(receivers.count == 4)
    #expect(receivers.allSatisfy { $0.fileTypes == ["public.png"] })
    let metadata = try #require(board.pasteboardItems)
    #expect(metadata.count == 4)
    #expect(metadata.allSatisfy { !$0.types.contains(.fileURL) && $0.types.contains(.png) })
    handle.begin(21)
    handle.end(21, operation: .copy)
    handle.urls = []
    handle.accesses = [:]
    let quit = Task {
      await ShotFileHandoff.drain()
      sample.pool.cleanSession()
    }
    // Neither enumerating the types nor the source reporting .copy is proof
    // of receipt. The destination can request its files after the drag ended.
    try await Task.sleep(for: .milliseconds(450))
    #expect(ShotFileHandoff.pending && sample.results.isEmpty)
    #expect(sample.urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    let names = try items.map { try name($0) }
    #expect(names == ["001-七巧截图.png", "002-七巧截图.png", "003-七巧截图.png", "004-七巧截图.png"])
    for index in [2, 0, 3, 1] {
      #expect(try write(items[index], to: sample.root.appendingPathComponent(names[index])))
    }
    await quit.value
    #expect(sample.results == [.copy])
    #expect(!sample.urls.contains { FileManager.default.fileExists(atPath: $0.path) })
    for (i, name) in names.enumerated() {
      #expect(try Data(contentsOf: sample.root.appendingPathComponent(name)) == sample.bytes[indices[i]])
    }
  }

  @Test func nativeDragProvidersStillWaitForEveryInlinePNG() async throws {
    let sample = try Sample(count: 4)
    defer { sample.clean() }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let drag = try ShotFileDrag(urls: sample.urls, accesses: sample.handle.accesses)
    let items = try #require(drag.writers as? [ShotFileItem])
    try #require(board.writeObjects(items.map(\.provider)))
    drag.bindInlineImages(to: board)
    let metadata = try #require(board.pasteboardItems)
    try #require(metadata.count == 4)
    #expect(metadata.allSatisfy { !$0.types.contains(.fileURL) && $0.types.contains(.png) })
    var completed: NSDragOperation?
    drag.finish(.copy, timeout: .seconds(3)) { completed = $0 }
    try await Task.sleep(for: .milliseconds(80))
    #expect(completed == nil)
    for i in [3, 1, 0, 2] {
      #expect(metadata[i].data(forType: .png) == sample.bytes[i])
      await Task.yield()
      if i != 2 { #expect(completed == nil) }
    }
    await ShotFileHandoff.drain()
    #expect(completed == .copy)
  }

  @Test func nameProbeThenOnlyInlineImageCompletesWithoutWaitingForAFile() async throws {
    let sample = try Sample()
    defer { sample.clean() }
    let item = try #require(try sample.handle.prepareWriters().first as? ShotFileItem)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try #require(board.writeObjects([item]))
    #expect(try name(item) == "七巧截图.png")
    sample.handle.begin(10)
    sample.handle.end(10, operation: .copy)
    #expect(ShotFileHandoff.pending)
    #expect(board.pasteboardItems?.first?.data(forType: .png) == sample.bytes[0])
    await ShotFileHandoff.drain()
    #expect(sample.results == [.copy])
  }

  @Test func lateFileRequestReusesTheImageAfterTheSourceWasReleased() async throws {
    let sample = try Sample(count: 2)
    defer { sample.clean() }
    let items = try #require(try sample.handle.prepareWriters() as? [ShotFileItem])
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try #require(board.writeObjects(items))
    let records = try #require(board.pasteboardItems)
    try #require(records.count == 2)
    sample.handle.begin(14)
    for i in items.indices {
      #expect(records[i].data(forType: .png) == sample.bytes[i])
    }
    sample.handle.end(14, operation: .copy)
    await ShotFileHandoff.drain()
    #expect(sample.results == [.copy])
    sample.handle.urls = []
    sample.handle.accesses = [:]
    sample.pool.cleanSession()
    #expect(sample.urls.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    try await Task.sleep(for: .milliseconds(50))
    for i in items.indices.reversed() {
      let item = items[i]
      let target = sample.root.appendingPathComponent(try name(item))
      let provider = item.provider
      _ = try #require(provider.delegate?.operationQueue?(for: provider))
      let received = try write(item, to: target)
      #expect(received)
      if received { #expect(try Data(contentsOf: target) == sample.bytes[i]) }
    }
    #expect(sample.results == [.copy])
  }

  @Test func destinationIsBoundBeforeReadingEvenWhenItsPathIsReused() throws {
    let sample = try Sample()
    defer { sample.clean() }
    let manager = FileManager.default
    let chosen = sample.root.appendingPathComponent("receiver", isDirectory: true)
    let moved = sample.root.appendingPathComponent("original", isDirectory: true)
    try manager.createDirectory(at: chosen, withIntermediateDirectories: false)
    let destination = chosen.appendingPathComponent("shot.png")
    let result = Result {
      try ShotFileHandoff.publish(to: destination) {
        try manager.moveItem(at: chosen, to: moved)
        try manager.createDirectory(at: chosen, withIntermediateDirectories: false)
        return sample.bytes[0]
      }
    }
    if case .success = result { Issue.record("不能将截图写入后来占用同一路径的目录") }
    #expect(try manager.contentsOfDirectory(atPath: chosen.path).isEmpty)
    #expect(try manager.contentsOfDirectory(atPath: moved.path).isEmpty)
  }

  @Test func nativeProviderOwnsItsSnapshotOnlyForItsOwnLifetime() async throws {
    let sample = try Sample()
    defer { sample.clean() }
    func send() async throws -> NSFilePromiseProvider {
      let item = try #require(try sample.handle.prepareWriters().first as? ShotFileItem)
      sample.handle.begin(17)
      #expect(item.pasteboardPropertyList(forType: .png) as? Data == sample.bytes[0])
      sample.handle.end(17, operation: .copy)
      await ShotFileHandoff.drain()
      return item.provider
    }
    var provider: NSFilePromiseProvider? = try await send()
    weak let writer: AnyObject? = provider?.delegate
    sample.handle.accesses = [:]
    sample.pool.cleanSession()
    try #require(writer != nil)
    let target = sample.root.appendingPathComponent("late.png")
    if let provider {
      #expect(try write(provider, to: target))
      #expect(try Data(contentsOf: target) == sample.bytes[0])
      let duplicate = sample.root.appendingPathComponent("duplicate.png")
      #expect(try !write(provider, to: duplicate))
      #expect(!FileManager.default.fileExists(atPath: duplicate.path))
    }
    provider = nil
    await Task.yield()
    #expect(writer == nil)
    #expect(sample.results == [.copy])
  }

  @Test func rejectedDragRevokesPreviouslyReadInlineDataAndLateFileRequest() async throws {
    let sample = try Sample()
    defer { sample.clean() }
    let item = try #require(try sample.handle.prepareWriters().first as? ShotFileItem)
    sample.handle.begin(15)
    #expect(item.pasteboardPropertyList(forType: .png) as? Data == sample.bytes[0])
    sample.handle.end(15, operation: [])
    await ShotFileHandoff.drain()
    #expect(item.pasteboardPropertyList(forType: .png) == nil)
    let target = sample.root.appendingPathComponent("cancelled.png")
    #expect(try !write(item, to: target))
    #expect(!ShotFileHandoff.pending)
    #expect(!FileManager.default.fileExists(atPath: target.path))
    #expect(sample.results == [[]])
  }

  @Test func publishedNameIsExclusiveEvenWhenACompetingFileAppearsDuringReading() throws {
    let sample = try Sample()
    defer { sample.clean() }
    let target = sample.root.appendingPathComponent("competing.png")
    let other = Data("属于接收应用的文件".utf8)
    let result = Result {
      try ShotFileHandoff.publish(to: target) {
        try other.write(to: target, options: .withoutOverwriting)
        return sample.bytes[0]
      }
    }
    if case .success = result { Issue.record("不能覆盖接收应用新建的文件") }
    #expect(try Data(contentsOf: target) == other)
    let rejected = sample.root.appendingPathComponent("incomplete.png")
    #expect(throws: ShelfImages.Failure.sourceChanged) {
      try ShotFileHandoff.publish(to: rejected) { throw ShelfImages.Failure.sourceChanged }
    }
    #expect(!FileManager.default.fileExists(atPath: rejected.path))
  }

  @Test func inlineReadsAndLatePromisesNeverSwitchToAReplacement() async throws {
    let sample = try Sample(count: 2)
    defer { sample.clean() }
    sample.handle.urls = [sample.urls[0]]
    let item = try #require(try sample.handle.prepareWriters().first as? ShotFileItem)
    sample.handle.begin(16)
    #expect(item.pasteboardPropertyList(forType: .png) as? Data == sample.bytes[0])
    try sample.bytes[1].write(to: sample.urls[0], options: .atomic)
    #expect(item.pasteboardPropertyList(forType: .png) as? Data == sample.bytes[0])
    sample.handle.end(16, operation: .copy)
    await ShotFileHandoff.drain()
    let target = sample.root.appendingPathComponent("original.png")
    let received = try write(item, to: target)
    #expect(received)
    if received { #expect(try Data(contentsOf: target) == sample.bytes[0]) }
    #expect(try Data(contentsOf: sample.urls[0]) == sample.bytes[1])
    #expect(sample.results == [.copy])
  }

  @Test func inlineGroupRemainsOrderedAndOnlyAcknowledgesAllReads() async throws {
    let sample = try Sample(count: 4)
    defer { sample.clean() }
    let indices = [2, 3, 1, 0]
    sample.handle.urls = indices.map { sample.urls[$0] }
    let items = try sample.handle.prepareWriters()
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try #require(board.writeObjects(items))
    let records = try #require(board.pasteboardItems)
    try #require(records.count == 4)
    sample.handle.begin(11)
    sample.handle.end(11, operation: .copy)
    for i in [3, 1, 0, 2] {
      #expect(records[i].data(forType: .png) == sample.bytes[indices[i]])
      await Task.yield()
      if i != 2 { #expect(sample.results.isEmpty) }
    }
    await ShotFileHandoff.drain()
    #expect(sample.results == [.copy])
  }

  @Test func mixedShelfSelectionHidesAllInlineImagesAboveTheCombinedLimit() async throws {
    let sample = try Sample(count: 2)
    defer { sample.clean() }
    let ordinary = sample.root.appendingPathComponent("普通文件.txt")
    try Data("用户文件".utf8).write(to: ordinary)
    let drag = try ShotFileDrag(urls: [sample.urls[1], ordinary, sample.urls[0]],
      accesses: sample.handle.accesses, inlineLimit: sample.bytes[0].count)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try #require(board.writeObjects(drag.writers))
    let records = try #require(board.pasteboardItems)
    try #require(records.count == 3)
    #expect(records[1].types.contains(.fileURL))
    #expect((drag.writers[1] as? NSURL) == ordinary as NSURL)
    let items = drag.writers.compactMap { $0 as? ShotFileItem }
    try #require(items.count == 2)
    for i in [0, 2] {
      #expect(!records[i].types.contains(.fileURL) && !records[i].types.contains(.png))
    }
    var result: NSDragOperation?
    drag.finish(.copy, timeout: .seconds(2)) { result = $0 }
    for (i, item) in items.enumerated() {
      let target = sample.root.appendingPathComponent(try name(item))
      #expect(try write(item, to: target))
      #expect(try Data(contentsOf: target) == sample.bytes[1 - i])
    }
    await ShotFileHandoff.drain()
    #expect(result == .copy)
    #expect(try Data(contentsOf: ordinary) == Data("用户文件".utf8))
  }

  @Test func claimedFileFailureDoesNotOverwriteOrConsumeRetry() async throws {
    let sample = try Sample()
    defer { sample.clean() }
    let item = try #require(try sample.handle.prepareWriters().first as? ShotFileItem)
    let provider = item.provider
    let queue = try #require(provider.delegate?.operationQueue?(for: provider))
    #expect(queue != OperationQueue.main)
    #expect(item.pasteboardPropertyList(forType: .png) as? Data == sample.bytes[0])
    let target = sample.root.appendingPathComponent("already.png")
    try Data([9]).write(to: target)
    sample.handle.begin(5)
    sample.handle.end(5, operation: .copy)
    await Task.yield()
    #expect(sample.results.isEmpty)
    #expect(try !write(item, to: target))
    await ShotFileHandoff.drain()
    #expect(sample.results == [[]])
    #expect(try Data(contentsOf: target) == Data([9]))
    let retry = try #require(try sample.handle.prepareWriters().first as? ShotFileItem)
    sample.handle.begin(6)
    let chosen = sample.root.appendingPathComponent("目标另选的名称.png")
    #expect(try write(retry, to: chosen))
    sample.handle.end(6, operation: .copy)
    await ShotFileHandoff.drain()
    #expect(sample.results == [[], .copy])
    #expect(try Data(contentsOf: chosen) == sample.bytes[0])
  }

  @Test func cancellationAndTimeoutRejectLateCallbacks() async throws {
    let sample = try Sample()
    defer { sample.clean() }
    sample.handle.promisedReadGrace = .milliseconds(35)
    for (index, op) in [NSDragOperation(), .copy].enumerated() {
      let item = try #require(try sample.handle.prepareWriters().first as? ShotFileItem)
      sample.handle.begin(index)
      sample.handle.end(index, operation: op)
      await ShotFileHandoff.drain()
      let url = sample.root.appendingPathComponent("should-not-exist.png")
      #expect(try !write(item, to: url))
      #expect(item.pasteboardPropertyList(forType: .png) == nil)
      #expect(!FileManager.default.fileExists(atPath: url.path))
    }
    #expect(sample.results == [[], []])
    #expect(try Data(contentsOf: sample.urls[0]) == sample.bytes[0])
  }

  @Test func rejectionDuringAWriteDrainsTheCallbackWithoutReportingSuccess() async throws {
    let sample = try Sample()
    defer { sample.clean() }
    let item = try #require(try sample.handle.prepareWriters().first as? ShotFileItem)
    let provider = item.provider
    let delegate = try #require(provider.delegate)
    let target = sample.root.appendingPathComponent("receiver.png")
    sample.handle.begin(7)
    // Invoke the delegate on this actor so the drag can end synchronously
    // at the exact point the receiver has the bytes but has not returned.
    delegate.filePromiseProvider(provider, writePromiseTo: target) { error in
      MainActor.assumeIsolated {
        #expect(error == nil)
        sample.handle.end(7, operation: [])
        sample.handle.accesses = [:]
        #expect(ShotFileHandoff.pending)
        #expect(sample.results.isEmpty)
        #expect(FileManager.default.fileExists(atPath: sample.urls[0].path))
      }
    }
    await ShotFileHandoff.drain()
    #expect(sample.results == [[]])
    #expect(try Data(contentsOf: target) == sample.bytes[0])
  }

  @Test func stopWaitingWithdrawsOnlyUnclaimedFilesAndPreservesTheBatch() async throws {
    let sample = try Sample(count: 2)
    defer { sample.clean() }
    let items = try #require(try sample.handle.prepareWriters() as? [ShotFileItem])
    let delivered = sample.root.appendingPathComponent("delivered.png")
    let withdrawn = sample.root.appendingPathComponent("withdrawn.png")
    var visibility = [Bool]()
    sample.handle.onWaiting = { request in
      visibility.append(request != nil)
      request?.cancelWaiting()
    }
    sample.handle.begin(18)
    sample.handle.onWaiting = { _ in Issue.record("不能把等待状态发送到重新绑定的暂存架") }
    #expect(try write(items[0], to: delivered))
    sample.handle.end(18, operation: .copy)
    await ShotFileHandoff.drain()
    #expect(visibility == [true, false])
    #expect(sample.results == [[]])
    #expect(try Data(contentsOf: delivered) == sample.bytes[0])
    #expect(try !write(items[1], to: withdrawn))
    #expect(!FileManager.default.fileExists(atPath: withdrawn.path))
    #expect(try sample.urls.map { try Data(contentsOf: $0) } == sample.bytes)
  }

  @Test func staleCancelActionCannotUndoAnActiveWriteOrAnAlreadyReadImage() async throws {
    let sample = try Sample(count: 2)
    defer { sample.clean() }
    let items = try #require(try sample.handle.prepareWriters() as? [ShotFileItem])
    let provider = items[1].provider
    let delegate = try #require(provider.delegate)
    let target = sample.root.appendingPathComponent("started.png")
    var visibility = [Bool]()
    sample.handle.onWaiting = { request in
      visibility.append(request != nil)
      guard let request else { return }
      delegate.filePromiseProvider(provider, writePromiseTo: target) { error in
        MainActor.assumeIsolated {
          #expect(error == nil)
          request.cancelWaiting()
        }
      }
    }
    sample.handle.begin(19)
    #expect(items[0].pasteboardPropertyList(forType: .png) as? Data == sample.bytes[0])
    sample.handle.end(19, operation: .copy)
    await ShotFileHandoff.drain()
    #expect(visibility == [true, false])
    #expect(sample.results == [.copy])
    #expect(try Data(contentsOf: target) == sample.bytes[1])
  }

  @Test func replacingASealedShotCannotSupplyNewBytesToEitherFormat() async throws {
    let sample = try Sample(count: 2)
    defer { sample.clean() }
    sample.handle.urls = [sample.urls[0]]
    let item = try #require(try sample.handle.prepareWriters().first as? ShotFileItem)
    sample.handle.begin(12)
    try sample.bytes[1].write(to: sample.urls[0], options: .atomic)
    #expect(item.pasteboardPropertyList(forType: .png) == nil)
    let output = sample.root.appendingPathComponent("unapproved.png")
    #expect(try !write(item, to: output))
    sample.handle.end(12, operation: .copy)
    await ShotFileHandoff.drain()
    #expect(sample.results == [[]])
    #expect(!FileManager.default.fileExists(atPath: output.path))
    sample.handle.urls = [sample.urls[1], sample.urls[0]]
    #expect(throws: ShelfImages.Failure.sourceChanged) { try sample.handle.prepareWriters() }
  }
}
