import AppKit
import Testing

@testable import Qiqiao

// Only hidden AppKit destinations, isolated shelf files and private boards.
@MainActor private final class CaptureReceiver {
  let model: Model
  let destination: UUID
  let receiver: FloatingShelfReceiver
  let panel: NSPanel
  let sender = ShelfDragSample()
  let handle = ShelfDrag.Handle()
  let board = NSPasteboard.withUniqueName()
  private let suite = UUID().uuidString
  private let defaults: UserDefaults
  private var outcomes = [NSDragOperation]()

  init() throws {
    _ = NSApplication.shared
    defaults = try #require(UserDefaults(suiteName: suite))
    model = Model(shelfActions: ShelfActions(defaults: defaults))
    destination = model.deck.selected
    receiver = FloatingShelfReceiver(model, id: destination)
    panel = NSPanel(contentRect: receiver.bounds, styleMask: [.borderless, .nonactivatingPanel],
                    backing: .buffered, defer: true)
    panel.isReleasedWhenClosed = false
    panel.contentView = receiver
    sender.draggingLocation = NSPoint(x: 94, y: 71)
    model.shelfActionRunner.services = .init(
      inspectCloud: { _ in .init() }, board: { [board] in board },
      reveal: { _ in Issue.record("不应打开访达") }, preview: { _ in Issue.record("不应打开预览") },
      choose: { _ in Issue.record("不应请求保存位置"); return nil })
    handle.onDrag = { [weak self] began, operation in
      if !began { self?.outcomes.append(operation) }
    }
  }

  func close() {
    model.contentTask?.cancel()
    model.shelfActionRunner.stop()
    panel.close()
    board.releaseGlobally()
    sender.draggingPasteboard.releaseGlobally()
    defaults.removePersistentDomain(forName: suite)
  }

  static func png(_ number: Int) throws -> Data {
    let context = try #require(CGContext(data: nil, width: 40, height: 24, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(gray: CGFloat(number) / 10, alpha: 1)
    context.fill(CGRect(x: 2, y: 3, width: 24, height: 12))
    return try Flatten.encodePNG(#require(context.makeImage()))
  }

  func drag(_ source: Shelf) throws {
    sender.draggingSource = handle
    handle.urls = source.urls
    handle.accesses = source.accesses
    let writers = try handle.prepareWriters()
    try #require(sender.draggingPasteboard.writeObjects(writers))
    handle.begin(sender.draggingSequenceNumber, board: sender.draggingPasteboard)
    try #require(receiver.draggingEntered(sender) == .copy)
  }

  func finish(_ operation: NSDragOperation, expecting result: NSDragOperation) async throws {
    handle.end(sender.draggingSequenceNumber, operation: operation)
    handle.urls = []
    handle.accesses = [:]
    await model.contentTask?.value
    let deadline = ContinuousClock.now + .seconds(2)
    while outcomes.isEmpty && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(outcomes == [result])
    #expect(model.contentTask == nil)
  }
}

@MainActor @Test func shelfCaptureDropPreservesOrderAndSealsIndependentCopies() async throws {
  let host = try CaptureReceiver()
  defer { host.close() }
  let model = host.model
  let batch = ShotBatch(model)
  model.shotBatch = batch
  let bytes = try [CaptureReceiver.png(2), CaptureReceiver.png(7)]
  for png in bytes { try await batch.receive(png, ticket: batch.begin()) }
  let source = try #require(batch.target)
  let reversed = batch.files.reversed().map(\.url)
  try host.drag(Shelf(urls: reversed, accesses: batch.accesses))
  // A SwiftUI rebind during the drag must not change the actual selection.
  host.handle.urls = []
  host.handle.accesses = [:]
  try #require(host.receiver.performDragOperation(host.sender))
  #expect(!host.receiver.performDragOperation(host.sender))
  try await host.finish(.copy, expecting: .copy)
  #expect(model.deck.pages.first(where: { $0.id == source })?.shelf.urls == batch.files.map(\.url))
  let copies = model.shelf.urls
  try #require(copies.count == 2 && Set(copies).isDisjoint(with: reversed))
  for (copy, expected) in zip(copies, bytes.reversed()) {
    let access = try #require(model.shelf.accesses[copy])
    #expect(access.sealedShot?.url == copy && access.captureUnchanged)
    #expect(try Data(contentsOf: copy) == expected)
  }
  batch.shutdown(discard: true)
  #expect(reversed.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
  try #require(model.runShelfAction(.copy, urls: copies) { _ in })
  await model.shelfActionRunner.wait()
  let items = try #require(host.board.pasteboardItems)
  #expect(items.compactMap { $0.data(forType: .png) } == Array(bytes.reversed()))
  #expect(items.allSatisfy { !$0.types.contains(.fileURL) })
  let version = host.board.changeCount
  try bytes[0].write(to: copies[0])
  for action: ShelfAction in [.copy, .duplicate, .zip, .preview] {
    #expect(!model.runShelfAction(action, urls: copies) { _ in })
  }
  #expect(host.board.changeCount == version)
  #expect(model.deck.snapshotForStorage(includingContent: true).files.isEmpty)
}

@MainActor @Test func shelfCaptureDropSurvivesClosingSourceBeforeIntakeCompletes() async throws {
  let host = try CaptureReceiver()
  defer { host.close() }
  let model = host.model
  let bytes = try CaptureReceiver.png(4)
  let batch = ShotBatch(model)
  model.shotBatch = batch
  try await batch.receive(bytes, ticket: batch.begin())
  let source = try #require(batch.files.first?.url)
  try host.drag(Shelf(urls: [source], accesses: batch.accesses))
  try #require(host.receiver.performDragOperation(host.sender))
  batch.shutdown(discard: true)
  try await host.finish(.copy, expecting: .copy)
  try #require(model.shelf.urls.count == 1)
  #expect(try Data(contentsOf: model.shelf.urls[0]) == bytes)
  #expect(!FileManager.default.fileExists(atPath: source.path))
}

@MainActor @Test(arguments: [false, true])
func shelfCaptureDropCancellationOrLateFailurePublishesNothing(cancel: Bool) async throws {
  let host = try CaptureReceiver()
  defer { host.close() }
  var original = try await Model.temporaryShot(CaptureReceiver.png(1))
  original.mergeSession(try await Model.temporaryShot(CaptureReceiver.png(2)))
  try host.model.deck.create()
  host.model.shelf = original
  try host.drag(original)
  try #require(host.receiver.performDragOperation(host.sender))
  // Change the second file after acceptance, before the first actor hop.
  if !cancel { try CaptureReceiver.png(3).write(to: original.urls[1]) }
  try await host.finish(cancel ? [] : .copy, expecting: [])
  #expect(host.model.note.contains("本批未加入"))
  #expect(host.model.deck.pages.first(where: { $0.id == host.destination })?.shelf.urls.isEmpty == true)
  #expect(host.model.shelf.urls == original.urls)
  #expect(try Data(contentsOf: original.urls[0]) == CaptureReceiver.png(1))
}

@MainActor @Test func shelfCaptureDropRejectsSelfAndCannotBeClaimedByAStaleOrExternalSource() async throws {
  let host = try CaptureReceiver()
  defer { host.close() }
  let original = try await Model.temporaryShot(CaptureReceiver.png(9))
  host.model.shelf = original
  try host.drag(original)
  let forged = ShelfDragSample()
  defer { forged.draggingPasteboard.releaseGlobally() }
  forged.draggingSource = host.handle
  #expect(throws: (any Error).self) { try ShelfDrag.Handle.claimCaptures(forged) }
  host.sender.draggingSource = nil
  #expect(try ShelfDrag.Handle.claimCaptures(host.sender) == nil)
  let external = try ShelfContentBoard.capture(host.sender.draggingPasteboard)
  #expect(try await external.decode() == [.promise(0)])
  host.sender.draggingSource = host.handle
  host.sender.draggingSequenceNumber += 1
  #expect(throws: (any Error).self) { try ShelfDrag.Handle.claimCaptures(host.sender) }
  host.sender.draggingSequenceNumber -= 1
  #expect(!host.receiver.performDragOperation(host.sender))
  try await host.finish([], expecting: [])
  #expect(host.model.shelf.urls == original.urls && original.accesses.values.allSatisfy(\.captureUnchanged))
}

@MainActor @Test(arguments: [ShelfAction.duplicate, .zip])
func floatingCaptureRejectsChangedSourceFromAnotherShelf(action: ShelfAction) async throws {
  let host = try CaptureReceiver()
  defer { host.close() }
  let model = host.model
  try model.deck.create()
  model.shelf = try await Model.temporaryShot(CaptureReceiver.png(2))
  let url = try #require(model.shelf.urls.first)
  try model.deck.select(host.destination)
  let sample = host.sender
  try #require(sample.draggingPasteboard.writeObjects([url as NSURL]))
  try #require(host.receiver.draggingEntered(sample) == .copy)
  sample.draggingLocation = NSPoint(x: action == .duplicate ? 94 : 140, y: 23)
  try #require(host.receiver.draggingUpdated(sample) == .copy)
  try #require(host.receiver.hover.action == action)
  try CaptureReceiver.png(3).write(to: url)
  #expect(!host.receiver.performDragOperation(sample))
  #expect(!model.shelfActionRunner.busy && model.shelf.urls.isEmpty)
  #expect(model.deck.selected == host.destination)
}

@MainActor @Test(arguments: [ShelfAction.duplicate, .zip])
func shelfCaptureSourceRechecksOtherShelfAfterChooser(action: ShelfAction) async throws {
  let host = try CaptureReceiver()
  defer { host.close() }
  let model = host.model
  let original = try CaptureReceiver.png(5)
  try model.deck.create()
  model.shelf = try await Model.temporaryShot(original)
  let url = try #require(model.shelf.urls.first)
  let path = url.path
  let alias = URL(fileURLWithPath: path.hasPrefix("/private/") ?
    String(path.dropFirst("/private".count)) : "/private" + path)
  try model.deck.select(host.destination)
  try #require(model.runShelfAction(.copy, urls: [alias]) { _ in })
  await model.shelfActionRunner.wait()
  #expect(host.board.data(forType: .png) == original && host.board.data(forType: .fileURL) == nil)
  let output = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: output) }
  let changed = try CaptureReceiver.png(6)
  var selected = false
  model.shelfActionRunner.services.choose = { _ in
    selected = true
    do { try changed.write(to: url) } catch { Issue.record("未能替换隔离样本") }
    return action == .zip ? output.appendingPathComponent("资料.zip") : output
  }
  try #require(model.runShelfAction(action, urls: [url]) { _ in })
  await model.shelfActionRunner.wait()
  #expect(selected && model.shelfActionRunner.lastResult.contains("变化"))
  #expect(try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty)
}

@MainActor @Test func shelfCaptureSourceRejectsUnownedTemporaryFilesAndAliases() async throws {
  let host = try CaptureReceiver()
  defer { host.close() }
  let shot = try await Model.temporaryShot(CaptureReceiver.png(5))
  let content = try ShelfAccess.materialize(.text("隔离"))
  defer { withExtendedLifetime((shot, content)) {} }
  let url = try #require(shot.urls.first)
  let link = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
  defer { try? FileManager.default.removeItem(at: link) }
  let version = host.board.changeCount
  for file in [url, link, content.url] {
    if file != content.url {
      let handle = ShelfDrag.Handle()
      handle.urls = [file]
      #expect(throws: ShelfImages.Failure.sourceChanged) { try handle.prepareWriters() }
      var shelf = Shelf()
      let intake = shelf.receive([file])
      #expect(intake.unavailable == 1 && shelf.urls.isEmpty)
      let old = link.appendingPathExtension("old")
      shelf.urls = [old]
      #expect(shelf.replace(old, with: file) == .unavailable && shelf.urls == [old])
    }
    for action: ShelfAction in [.copy, .duplicate, .zip, .paths, .preview] {
      #expect(!host.model.runShelfAction(action, urls: [file]) { _ in })
    }
  }
  #expect(host.board.changeCount == version && !host.model.shelfActionRunner.busy)
}

@MainActor @Test func shelfCaptureDropMixedSelectionKeepsOrdinaryFileAndOriginalOrder() async throws {
  let host = try CaptureReceiver()
  defer { host.close() }
  let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
  try Data("普通资料".utf8).write(to: file)
  defer { try? FileManager.default.removeItem(at: file) }
  var source = Shelf(urls: [file])
  source.mergeSession(try await Model.temporaryShot(CaptureReceiver.png(3)))
  host.model.shelf = source
  try host.drag(source)
  try #require(host.model.acceptShelfDrop(host.sender, to: .new, activate: true))
  try await host.finish(.copy, expecting: .generic)
  #expect(host.model.deck.pages.first?.shelf.urls == source.urls)
  let received = host.model.shelf
  try #require(received.urls.count == 2 && received.urls.first == file)
  #expect(received.urls[1] != source.urls[1])
  #expect(received.accesses[received.urls[1]]?.sealedShot?.url == received.urls[1])
  #expect(try Data(contentsOf: received.urls[1]) == Data(contentsOf: source.urls[1]))
}

@MainActor @Test func shelfCaptureDropClosingDestinationNeverPublishesIntoTheCurrentShelf() async throws {
  let host = try CaptureReceiver()
  defer { host.close() }
  let source = try await Model.temporaryShot(CaptureReceiver.png(4))
  try host.model.deck.create()
  host.model.shelf = source
  let origin = host.model.deck.selected
  try host.drag(source)
  try #require(host.receiver.performDragOperation(host.sender))
  try host.model.deck.select(host.destination)
  try host.model.deck.close()
  try await host.finish(.copy, expecting: [])
  #expect(host.model.deck.selected == origin && host.model.deck.pages.count == 1)
  #expect(host.model.shelf.urls == source.urls && source.accesses.values.allSatisfy(\.captureUnchanged))
}

@MainActor @Test(arguments: [ShelfAction.duplicate, .zip])
func floatingCaptureDeliversTheOriginalFromAnInactiveShelf(action: ShelfAction) async throws {
  let host = try CaptureReceiver()
  defer { host.close() }
  let model = host.model
  let png = try CaptureReceiver.png(4)
  try model.deck.create()
  model.shelf = try await Model.temporaryShot(png)
  let url = try #require(model.shelf.urls.first)
  try model.deck.select(host.destination)
  let output = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: output) }
  let archive = output.appendingPathComponent("资料.zip")
  model.shelfActionRunner.services.choose = { $0 == .zip ? archive : output }
  let sample = host.sender
  try #require(sample.draggingPasteboard.writeObjects([url as NSURL]))
  try #require(host.receiver.draggingEntered(sample) == .copy)
  sample.draggingLocation = NSPoint(x: action == .duplicate ? 94 : 140, y: 23)
  try #require(host.receiver.draggingUpdated(sample) == .copy)
  try #require(host.receiver.hover.action == action)
  try #require(host.receiver.performDragOperation(sample))
  await model.shelfActionRunner.wait()
  #expect(model.deck.selected == host.destination && model.shelf.urls.isEmpty)
  #expect(try Data(contentsOf: url) == png)
  if action == .duplicate {
    #expect(try Data(contentsOf: output.appendingPathComponent(url.lastPathComponent)) == png)
  } else {
    let bytes = try Data(contentsOf: archive)
    try ArchiveNames.inspect(bytes) { _, _ in Issue.record("ZIP 路径未标记 UTF-8") }
    #expect(bytes.range(of: Data(url.lastPathComponent.utf8)) != nil)
  }
}
