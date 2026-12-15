import AppKit
import CryptoKit
import Foundation
import Testing

@testable import Qiqiao

#if DEBUG || PREVIEW_FIXTURES
  @MainActor private func receivePromises(
    _ model: Model, to target: ShelfTarget, names: [String] = ["附件.txt"],
    inputs: [ShelfInput] = [.promise(0)], failing: String? = nil, pending: Bool = false
  ) throws -> Task<Void, Never> {
    let directory = try ShelfPromiseDirectory()
    let sources: [ShelfPromiseReader.Source] = names.map { name in
      { destination, queue, reader in
        // Simulate an unresponsive sender so cancellation must interrupt the pending read.
        if pending { return [name] }
        let url = destination.appendingPathComponent(name)
        queue.addOperation {
          do {
            if name == failing { throw CocoaError(.fileWriteUnknown) }
            try Data(name.utf8).write(to: url, options: .withoutOverwriting)
            reader(url, nil)
          } catch {
            reader(url, error)
          }
        }
        return [name]
      }
    }
    let task = try ShelfPromiseReader.start(sources, in: directory, timeout: .seconds(5)) { _ in }
    try #require(
      model.acceptPromises(
        in: directory, task: task, inputs: inputs, to: target, activate: true))
    #expect(model.promiseProgress == 0 && !model.acceptsShelfFiles)
    return try #require(model.contentTask)
  }

  @MainActor @Test func promiseIntakeKeepsOrderAndFocusAndOmitsTemporaryFilesFromStorage()
    async throws
  {
    let model = Model()
    let original = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).standardizedFileURL
    try Data([42]).write(to: original)
    defer { try? FileManager.default.removeItem(at: original) }
    let page = model.deck.selected
    let destination = model.deck.current.name
    let started = ContinuousClock.now
    let intake = try receivePromises(
      model, to: .page(page), names: ["甲.txt", "乙.txt"],
      inputs: [.promise(0), .content(.text("备注")), .file(original), .promise(1)])
    try model.deck.create()
    let current = model.deck.selected
    #expect(model.promiseDestination == "接收至「" + destination + "」")
    #expect(model.deck.current.name != destination)
    model.tab = .paste
    model.query = "继续搜索"
    await intake.value

    #expect(model.contentTask == nil && model.contentPage == nil && model.promiseProgress == nil)
    #expect(model.deck.selected == current && model.shelf.urls.isEmpty)
    #expect(model.tab == .paste && model.query == "继续搜索")
    let shelf = try #require(model.deck.pages.first(where: { $0.id == page })?.shelf)
    let urls = shelf.urls
    let elapsed = started.duration(to: .now)
    try #require(urls.count == 4, "received \(urls.count) in \(elapsed), result: \(model.note)")
    #expect(urls[0].lastPathComponent == "甲.txt" && urls[3].lastPathComponent == "乙.txt")
    #expect(shelf.accesses[urls[1]]?.content == .text("备注") && urls[2] == original)
    for url in [urls[0], urls[3]] {
      #expect(shelf.accesses[url]?.isPromised == true)
      #expect(try Data(contentsOf: url) == Data(url.lastPathComponent.utf8))
    }
    for include in [false, true] {
      let snapshot = model.deck.snapshotForStorage(includingContent: include)
      let expected = include ? [urls[1], original] : [original]
      #expect(snapshot.files == expected)
      #expect(snapshot.layout?.items.map(\.urls) == [expected, []])
      #expect(snapshot.accesses[urls[0]] == nil && snapshot.accesses[urls[3]] == nil)
    }
    #expect(try Data(contentsOf: original) == Data([42]))
  }

  @MainActor @Test func promiseIntakeRestoredSelectionDoesNotStealFocus() async throws {
    let model = Model()
    let origin = model.deck.selected
    model.tab = .paste
    model.query = "继续搜索"
    let task = try receivePromises(model, to: .new)
    try model.deck.create()
    try model.deck.select(origin)
    await task.value
    #expect(model.deck.selected == origin && model.shelf.urls.isEmpty)
    #expect(model.tab == .paste && model.query == "继续搜索")
    #expect(model.deck.pages.count == 3 && model.deck.pages.last?.shelf.urls.count == 1)
  }

  @MainActor @Test func promiseIntakeCancellationAndClosedTargetCannotRevivePendingWrites()
    async throws
  {
    let model = Model()
    let first = model.deck.selected
    let cancelled = try receivePromises(model, to: .new, pending: true)
    #expect(model.promiseDestination == "接收至新暂存架")
    cancelled.cancel()
    await cancelled.value
    #expect(model.deck.pages.count == 1 && model.deck.selected == first)
    #expect(model.shelf.urls.isEmpty && model.acceptsShelfFiles)

    try model.deck.create()
    let second = model.deck.selected
    let closing = try receivePromises(model, to: .page(second), pending: true)
    model.closeShelf(second)
    #expect(model.note == "已关闭，正在接收的内容未加入")
    #expect(closing.isCancelled)
    #expect(model.promiseDestination == "目标暂存架已关闭")
    try model.deck.reopen()
    await closing.value
    #expect(model.deck.selected == second && model.deck.pages.count == 2)
    #expect(model.deck.pages.allSatisfy { $0.shelf.urls.isEmpty && $0.shelf.accesses.isEmpty })
    #expect(model.contentTask == nil && model.contentPage == nil && model.promiseProgress == nil)
  }

  @MainActor @Test func promiseIntakeCannotCreateAPageAfterSessionReplacement() async throws {
    for saved in [false, true] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let store = Vault(.shelf, directory: root, testKey: SymmetricKey(size: .bits256))
      if saved { try await store.save(LibrarySnapshot()) }
      let reader = Retention(.shelf, store: store)
      let model = Model()
      try model.deck.create()
      let pending = try receivePromises(model, to: .new, pending: true)
      defer { pending.cancel() }
      reader.restore(model, replaceSession: true)
      await reader.drain()
      #expect(reader.error.isEmpty && reader.enabled && !reader.includesContent)
      try #require(pending.isCancelled)
      await pending.value
      #expect(model.deck.isDefaultPage && model.shelf.urls.isEmpty && model.acceptsShelfFiles)
      #expect(model.note == "暂存架已重新载入，接收已取消，本批未加入")
    }
  }

  @MainActor @Test func promiseIntakeExplainsBusyDestinationAfterDelivery() async throws {
    let model = Model()
    let intake = try receivePromises(model, to: .new)
    model.busy = true
    await intake.value
    #expect(model.note == "暂存架正忙，本批未加入，请稍后重新拖入")
    #expect(model.deck.isDefaultPage && model.shelf.urls.isEmpty)
    model.busy = false
    let retry = try receivePromises(model, to: .new)
    await retry.value
    #expect(model.deck.pages.count == 2 && model.shelf.urls.count == 1)
  }

  @MainActor @Test func promiseIntakeMixedMissingReferenceIsNotAProviderFailure() async throws {
    let model = Model()
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).standardizedFileURL
    try Data([42]).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let intake = try receivePromises(model, to: .new, inputs: [.promise(0), .file(url)])
    try FileManager.default.removeItem(at: url)
    await intake.value
    #expect(model.note == "部分内容无法读取，本批未加入，请检查后重新拖入")
    #expect(model.deck.isDefaultPage && model.shelf.urls.isEmpty && model.contentTask == nil)
    #expect(model.promiseProgress == nil && model.contentPage == nil)
  }

  @MainActor @Test func promiseIntakeArchiveConflictBeforeAndDuringDelivery() async throws {
    let model = Model()
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let intake = try receivePromises(model, to: .new)
    model.shelfStorage.previewConflict(true)
    await intake.value
    let reason = "暂存架存档不可用，本批未加入，请先检查存档"
    #expect(model.note == reason)
    #expect(model.contentTask == nil && model.promiseProgress == nil && model.contentPage == nil)
    #expect(model.receiveServiceContent(board, service: .current) == reason)
    #expect(!model.acceptShelfBoard(board, to: .new, activate: true))
    #expect(model.note == reason)
    #expect(model.deck.isDefaultPage && model.shelf.urls.isEmpty)
  }

  @MainActor @Test func promiseIntakeSleepKeepsReasonUntilAcknowledgedOrRetried() async throws {
    _ = NSApplication.shared
    let model = Model()
    let host = Qiqiao.Host(model: model)
    let screen = Notification(name: NSWorkspace.screensDidSleepNotification)
    for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
      NSWorkspace.sessionDidResignActiveNotification] {
      let intake = try receivePromises(model, to: .new, pending: true)
      host.clearDesktopContent(Notification(name: name))
      let reason = model.note
      #expect(reason.contains("未加入") && reason.contains("重新添加"))
      host.clearDesktopContent(screen)
      await intake.value
      #expect(intake.isCancelled && model.contentTask == nil && model.promiseProgress == nil)
      #expect(model.deck.isDefaultPage && model.shelf.urls.isEmpty)
      #expect(model.note == reason && model.shelfIntakeIssue == reason)
      model.say("其他模块反馈")
      #expect(model.shelfIntakeIssue == reason)
      model.dismissShelfIssue()
      #expect(model.shelfIntakeIssue == nil && model.note == "其他模块反馈")
    }
    let retry = try receivePromises(model, to: .new)
    await retry.value
    host.clearDesktopContent(screen)
    #expect(model.shelfIntakeIssue == nil && model.shelf.urls.count == 1)
  }

  @MainActor @Test func promiseIntakeLockedArchiveAlsoRejectsPickerFiles() throws {
    let model = Model()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data([42]).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    model.shelfStorage.previewConflict(true)
    #expect(!model.add([url], to: .new))
    #expect(model.note == ShelfIntakeError.archive.rawValue)
    #expect(model.deck.isDefaultPage && model.shelf.urls.isEmpty)
    #expect(try Data(contentsOf: url) == Data([42]))
  }

  @MainActor @Test func promiseIntakeUserCancelKeepsReasonAfterTaskFinishes() async throws {
    let model = Model()
    let intake = try receivePromises(model, to: .new, pending: true)
    model.cancelPromises()
    model.interruptShelfIntake("不应替换用户取消的提示")
    await intake.value
    #expect(model.shelfIntakeIssue == nil)
    #expect(intake.isCancelled && model.note == "已取消接收，本批未加入暂存架")
    #expect(model.contentTask == nil && model.promiseProgress == nil && model.contentPage == nil)
    #expect(model.deck.isDefaultPage && model.shelf.urls.isEmpty)
  }

  @MainActor @Test func promiseIntakeCallbackFailureRejectsWholeBatchAndAllowsRetry() async throws {
    let model = Model()
    let page = model.deck.selected
    let revision = model.deck.fileRevision
    let failed = try receivePromises(
      model, to: .new, names: ["成功.txt", "失败.txt"],
      inputs: [.content(.text("不可单独加入")), .promise(0), .promise(1)], failing: "失败.txt")
    await failed.value
    #expect(model.note == "来源未能提供完整文件，请重新拖入")
    #expect(model.shelfIntakeIssue == model.note)
    #expect(model.deck.fileRevision == revision && model.deck.selected == page)
    #expect(model.deck.pages.count == 1 && model.shelf.urls.isEmpty && model.acceptsShelfFiles)
    let retry = try receivePromises(model, to: .new)
    await retry.value
    #expect(model.shelfIntakeIssue == nil)
    #expect(model.deck.pages.count == 2 && model.deck.selected != page)
    let file = try #require(model.shelf.urls.first)
    #expect(model.shelf.urls.count == 1 && model.shelf.accesses[file]?.isPromised == true)
    #expect(try Data(contentsOf: file) == Data("附件.txt".utf8))
  }

  @MainActor @Test func promiseIntakeNamesTheLimitWhenOneFileIsOversized() async throws {
    let model = Model()
    let page = model.deck.selected
    let directory = try ShelfPromiseDirectory()
    let file = directory.url.appendingPathComponent("oversized.bin")
    try Data().write(to: file)
    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: 512 * 1024 * 1024 + 1)
    try handle.close()
    // The directory refuses this one file before the reader applies its shared
    // budget. The shelf can only repeat the reason reported by the callback.
    let source: ShelfPromiseReader.Source = { _, queue, reader in
      queue.addOperation { reader(file, nil) }
      return ["oversized.bin"]
    }
    let delivery = try ShelfPromiseReader.start([source], in: directory) { _ in }
    try #require(
      model.acceptPromises(
        in: directory, task: delivery, inputs: [.promise(0)], to: .page(page), activate: true))
    let intake = try #require(model.contentTask)
    await intake.value

    #expect(model.note == "单次拖入的文件合计不能超过 512 MiB")
    #expect(model.deck.pages.count == 1 && model.deck.selected == page)
    #expect(model.shelf.urls.isEmpty && model.shelf.accesses.isEmpty)
    #expect(model.acceptsShelfFiles && model.contentPage == nil && model.promiseProgress == nil)
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }

  @MainActor private func exportAfterReopeningSharedPromise(_ model: Model, into folder: URL)
    async throws -> (source: URL, exported: URL)
  {
    let first = model.deck.selected
    let intake = try receivePromises(model, to: .page(first))
    await intake.value
    let url = try #require(model.shelf.urls.first)
    try model.deck.create()
    let second = model.deck.selected
    try model.deck.select(first)
    try model.deck.transfer([url], to: second, copy: true)
    model.remove(url)
    try model.deck.select(second)
    try model.deck.close()
    #expect(model.deck.snapshot.files.isEmpty && FileManager.default.fileExists(atPath: url.path))
    try model.deck.reopen()
    #expect(model.deck.selected == second && model.shelf.urls == [url])
    #expect(model.shelf.accesses[url]?.isPromised == true)

    let export = try #require(ShelfDestination([url], shelf: model.shelf))
    model.remove(url)
    #expect(model.deck.snapshot.files.isEmpty && export.readable())
    let copies = try await ShelfFiles.copy(export.files, to: folder)
    withExtendedLifetime(export) {}
    return (url, try #require(copies.first))
  }

  @MainActor @Test func promiseIntakeReleasesSharedFileOnlyAfterLastExport() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = Model()
    let result = try await exportAfterReopeningSharedPromise(model, into: folder)
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while FileManager.default.fileExists(atPath: result.source.path), ContinuousClock.now < deadline
    {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(!FileManager.default.fileExists(atPath: result.source.path))
    #expect(try Data(contentsOf: result.exported) == Data("附件.txt".utf8))
    #expect(model.deck.snapshot.files.isEmpty)
  }
#endif
