import AppKit
import CryptoKit
import Testing

@testable import Qiqiao

@MainActor @Suite(.serialized)
struct ShotExitTests {
  @Test(arguments: [false, true])
  func quitRechecksScreenshotAddedWhileWaitingForIntake(alreadyHadOne: Bool) async throws {
    _ = NSApplication.shared
    let model = Model()
    let host = Qiqiao.Host(model: model)
    let bitmap = try #require(CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    bitmap.setFillColor(gray: 0.5, alpha: 1)
    bitmap.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
    let bytes = try Flatten.encodePNG(#require(bitmap.makeImage()))
    if alreadyHadOne {
      model.shelveScreenshot(bytes) { _ in }
      await model.contentTask?.value
      try #require(model.deck.hasTemporaryShots)
    }
    var messages = [String]()
    host.presentQuitAlert = { alert in
      messages.append(alert.messageText)
      if alreadyHadOne && messages.count == 1 { return .alertSecondButtonReturn }
      model.busy = true  // Avoid revealing the real workspace during this test.
      return .alertFirstButtonReturn
    }
    model.shelveScreenshot(bytes) { _ in }
    try #require(model.contentTask != nil)
    var result: Bool?
    let response = host.prepareForTermination { result = $0 }
    try #require(response == .terminateLater)
    let limit = ContinuousClock.now + .seconds(3)
    while result == nil && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
    model.busy = false
    #expect(result == false && !host.isTerminating)
    #expect(messages == Array(repeating: "退出会清除临时截图", count: alreadyHadOne ? 2 : 1))
    let urls = model.deck.pages.flatMap(\.shelf.urls)
    #expect(urls.count == (alreadyHadOne ? 2 : 1))
    for url in urls { #expect(try Data(contentsOf: url) == bytes) }
  }

  @Test func quittingWhileCompressingReturnsToTheSheetBeforeAskingToDiscard() throws {
    _ = NSApplication.shared
    let model = Model()
    let host = Qiqiao.Host(model: model)
    let batch = ShotBatch(model)
    model.shotBatch = batch
    defer { batch.shutdown(discard: true) }
    _ = try batch.begin()
    batch.windows.review(batch)
    let owner = try #require(batch.windows.panel)
    let sheet = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 360, height: 220),
                        styleMask: .titled, backing: .buffered, defer: false)
    owner.beginSheet(sheet)
    defer { owner.endSheet(sheet) }
    try #require(owner.attachedSheet === sheet)
    host.presentQuitAlert = { _ in
      Issue.record("已有压缩预览时不应叠加退出确认")
      return .alertFirstButtonReturn
    }
    let reply = host.prepareForTermination { _ in Issue.record("应直接返回预览") }
    #expect(reply == .terminateCancel && !host.isTerminating && owner.attachedSheet === sheet)
    #expect(model.shotBatch === batch && batch.hasWork)
  }

  @Test(arguments: [false, true])
  func cancellingQuitProtectsFirstDraft(inEditor: Bool) throws {
    _ = NSApplication.shared
    let model = Model()
    let host = Qiqiao.Host(model: model)
    let batch = ShotBatch(model)
    model.shotBatch = batch
    defer { batch.shutdown(discard: true) }
    let ticket = try batch.begin()
    if inEditor { batch.edit(ticket) }
    var prompts = 0
    host.presentQuitAlert = { alert in
      prompts += 1
      #expect(alert.informativeText.contains(inEditor ? "正在编辑" : "框选或标注"))
      return .alertFirstButtonReturn
    }
    let reply = host.prepareForTermination { _ in Issue.record("空闲编辑应同步返回") }
    #expect(reply == .terminateCancel && prompts == 1)
    #expect(batch.phase == (inEditor ? .editing : .selecting) && batch.count == 0 && !host.isTerminating)
    if !inEditor {
      batch.edit(ticket)
      #expect(batch.phase == .editing)
    }
  }

  private func modelWithStorageConflict(in temp: URL) async throws -> Model {
    func item(_ name: String) -> Clip {
      Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data(name.utf8)]],
           title: name, source: "隔离", size: name.utf8.count)
    }
    // Genuine conflict in a disposable vault. No real account or keychain.
    let store = Vault(.history, directory: temp, testKey: SymmetricKey(size: .bits256))
    try await store.save(.init(clips: [item("存档")]))
    let model = Model(historyStore: store)
    model.history = History(entries: [item("本次")], boards: [ClipBoard(name: "本地", tint: .blue)])
    model.historyStorage.restore(model)
    await model.historyStorage.drain()
    try #require(model.needsSaveWarning)
    return model
  }

  @Test func quitRechecksAFileClaimMadeInsideTheStorageAlert() async throws {
    _ = NSApplication.shared
    let temp = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: temp) }
    let model = try await modelWithStorageConflict(in: temp)
    let host = Qiqiao.Host(model: model)
    var drained = false
    var prompts = 0
    host.presentQuitAlert = { _ in
      prompts += 1
      ShotFileHandoff.track {
        await Task.yield()
        drained = true
      }
      return .alertSecondButtonReturn
    }
    var result: Bool?
    let status = host.prepareForTermination {
      #expect(drained && !ShotFileHandoff.pending)
      result = $0
    }
    #expect(status == .terminateLater && result == nil)
    let limit = ContinuousClock.now + .seconds(3)
    while result == nil && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
    #expect(result == true && prompts == 1)
  }

  @Test(arguments: [false, true])
  func secondaryQuitVetoKeepsFolderStreamAndRecordingSchedule(asynchronous: Bool) async throws {
    _ = NSApplication.shared
    let temp = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let watched = temp.appendingPathComponent("input", isDirectory: true)
    try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }
    let model = try await modelWithStorageConflict(in: temp)
    let host = Qiqiao.Host(model: model)
    let batch = ShotBatch(model)
    model.shotBatch = batch
    defer { batch.shutdown(discard: true) }
    batch.edit(try batch.begin())
    model.folderWatch.start(folder: watched, page: model.deck.selected, filter: .all, keyword: "", model: model)
    let board = NSPasteboard.withUniqueName()
    defer {
      model.folderWatch.stop()
      model.record(false)
      board.releaseGlobally()
      model.contentTask = nil
    }
    model.startWatching(board) { ("local.fixture", "测试") }
    if asynchronous {
      model.pauseRecording(seconds: 60)
      model.contentTask = Task {}
    }
    let deadline = model.resumeTime
    var titles: [String] = []
    host.presentQuitAlert = { alert in
      titles.append(alert.messageText)
      return titles.count == 1 ? .alertSecondButtonReturn : .alertFirstButtonReturn
    }
    var result: Bool?
    let status = host.prepareForTermination { result = $0 }
    if asynchronous {
      try #require(status == .terminateLater)
      for _ in 0..<100 where result == nil { try await Task.sleep(for: .milliseconds(10)) }
      #expect(result == false && deadline != nil)
    } else {
      #expect(status == .terminateCancel && result == nil)
    }
    #expect(titles == ["退出会清除临时截图", "有内容未能保存"])
    #expect(!host.isTerminating && batch.phase == .editing)
    #expect(model.folderWatch.rows.first?.paused == false)
    #expect(model.resumeTime == deadline && model.recording == !asynchronous)
  }
}
