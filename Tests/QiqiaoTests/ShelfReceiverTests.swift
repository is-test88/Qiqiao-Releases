import AppKit
import Testing

@testable import Qiqiao

@MainActor private final class ShelfDragSample: NSObject, NSDraggingInfo {
  var draggingSourceOperationMask: NSDragOperation = .copy
  var draggingDestinationWindow: NSWindow?
  var draggingLocation: NSPoint = .zero
  var draggedImageLocation: NSPoint = .zero
  nonisolated var draggedImage: NSImage? { nil }
  let draggingPasteboard = NSPasteboard.withUniqueName()
  var draggingSource: Any?
  var draggingSequenceNumber = 1
  var draggingFormation: NSDraggingFormation = .pile
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1
  var springLoadingHighlight: NSSpringLoadingHighlight = .none
  func resetSpringLoading() {}
  func slideDraggedImage(to screenPoint: NSPoint) {}
  nonisolated override func namesOfPromisedFilesDropped(atDestination dropDestination: URL)
    -> [String]?
  { nil }
  func enumerateDraggingItems(
    options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
    searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
}

@Test @MainActor func floatingReceiverOnlyCommitsOnCopyDrop() async throws {
  let model = Model()
  let page = model.deck.selected
  try model.deck.create()
  let receiver = FloatingShelfReceiver(model, id: page)
  let panel = NSPanel(
    contentRect: receiver.bounds, styleMask: [.borderless, .nonactivatingPanel],
    backing: .buffered, defer: true)
  panel.isReleasedWhenClosed = false
  panel.contentView = receiver
  defer { panel.close() }
  let sample = ShelfDragSample()
  defer { sample.draggingPasteboard.releaseGlobally() }
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data([7]).write(to: file)
  defer { try? FileManager.default.removeItem(at: file) }
  #expect(sample.draggingPasteboard.writeObjects([file as NSURL]))
  sample.draggingSourceOperationMask = .move
  #expect(receiver.draggingEntered(sample).isEmpty)
  sample.draggingSourceOperationMask = .copy
  sample.draggingSource = receiver
  #expect(receiver.draggingEntered(sample).isEmpty)
  sample.draggingSource = nil
  #expect(receiver.draggingEntered(sample) == .copy)
  #expect(receiver.hover.active)
  #expect(model.deck.snapshot.files.isEmpty)
  receiver.draggingExited(sample)
  #expect(!receiver.performDragOperation(sample))
  #expect(model.deck.snapshot.files.isEmpty)
  #expect(receiver.draggingEntered(sample) == .copy)
  #expect(receiver.performDragOperation(sample))
  #expect(!receiver.hover.active)
  #expect(model.shelf.urls.isEmpty && model.deck.pages.first?.shelf.urls.count == 1)
  #expect(try Data(contentsOf: file) == Data([7]))
  #expect(receiver.rejection == nil)
  #expect(receiver.draggingEntered(sample) == .copy)
  #expect(!receiver.performDragOperation(sample))
  let feedback = try #require(receiver.rejection)
  try await Task.sleep(for: .milliseconds(350))
  #expect(receiver.hover.feedback == "没有新增文件")
  await feedback.value
  #expect(receiver.hover.feedback.isEmpty)
  #expect(model.deck.pages.first?.shelf.urls.count == 1)
  #expect(!panel.isVisible)
}

@Test @MainActor func floatingReceiverArmsOnlyAfterVisitingShelfAndChecksDropAgain() throws {
  let suite = "ShelfReceiverTests." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let actions = ShelfActions(defaults: defaults)
  let model = Model(shelfActions: actions)
  let receiver = FloatingShelfReceiver(model, id: model.deck.selected)
  let panel = NSPanel(
    contentRect: receiver.bounds, styleMask: [.borderless, .nonactivatingPanel],
    backing: .buffered, defer: true)
  panel.isReleasedWhenClosed = false
  panel.contentView = receiver
  defer { panel.close() }
  let sample = ShelfDragSample()
  defer { sample.draggingPasteboard.releaseGlobally() }
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data([9]).write(to: file)
  defer { try? FileManager.default.removeItem(at: file) }
  #expect(sample.draggingPasteboard.writeObjects([file as NSURL]))
  var calls: [ShelfAction] = []
  receiver.actionRunner = { action, urls, feedback in
    calls.append(action)
    #expect(urls.map(\.lastPathComponent) == [file.lastPathComponent])
    feedback("已执行")
    return action == .paths
  }
  let center = NSPoint(x: 94, y: 71)
  let first = NSPoint(x: 48, y: 23)
  sample.draggingLocation = first
  #expect(receiver.draggingEntered(sample) == .copy)
  #expect(receiver.draggingUpdated(sample) == .copy)
  #expect(!receiver.hover.armed && receiver.hover.action == nil)
  receiver.draggingExited(sample)

  func highlight() {
    sample.draggingSequenceNumber += 1
    sample.draggingLocation = center
    #expect(receiver.draggingEntered(sample) == .copy)
    #expect(receiver.hover.armed && receiver.hover.action == nil)
    sample.draggingLocation = first
    #expect(receiver.draggingUpdated(sample) == .copy)
    #expect(receiver.hover.action == .paths)
  }

  highlight()
  sample.draggingLocation = NSPoint(x: 71, y: 23)
  #expect(receiver.draggingUpdated(sample) == .copy)
  #expect(receiver.hover.action == nil)
  sample.draggingLocation = NSPoint(x: 94, y: 23)
  #expect(receiver.draggingUpdated(sample) == .copy)
  #expect(receiver.hover.action == .duplicate)
  sample.draggingLocation = NSPoint(x: 140, y: 23)
  #expect(receiver.draggingUpdated(sample) == .copy)
  #expect(receiver.hover.action == .zip)
  receiver.draggingExited(sample)
  #expect(!receiver.hover.armed && !receiver.hover.active && receiver.hover.action == nil)
  #expect(!receiver.performDragOperation(sample))

  highlight()
  sample.draggingLocation = center
  #expect(!receiver.performDragOperation(sample))
  highlight()
  sample.draggingSourceOperationMask = .move
  #expect(!receiver.performDragOperation(sample))
  sample.draggingSourceOperationMask = .copy
  highlight()
  model.busy = true
  #expect(!receiver.performDragOperation(sample))
  model.busy = false
  highlight()
  sample.draggingSource = NSObject()
  #expect(!receiver.performDragOperation(sample))
  sample.draggingSource = nil
  highlight()
  sample.draggingPasteboard.clearContents()
  #expect(sample.draggingPasteboard.writeObjects([file as NSURL]))
  #expect(!receiver.performDragOperation(sample))
  highlight()
  actions.toggle(.paths)
  #expect(!receiver.performDragOperation(sample))
  actions.reset()
  #expect(calls.isEmpty && model.shelf.urls.isEmpty)

  highlight()
  #expect(receiver.performDragOperation(sample))
  #expect(receiver.hover.feedback == "已执行")
  #expect(!receiver.performDragOperation(sample))
  highlight()
  sample.draggingLocation = NSPoint(x: 94, y: 23)
  #expect(receiver.draggingUpdated(sample) == .copy)
  #expect(!receiver.performDragOperation(sample))
  #expect(calls == [.paths, .duplicate])
  #expect(model.shelf.urls.isEmpty)

  sample.draggingLocation = first
  #expect(receiver.draggingEntered(sample) == .copy)
  #expect(receiver.performDragOperation(sample))
  #expect(model.shelf.urls.count == 1)
  #expect(calls.count == 2)
}

@Test @MainActor func floatingReceiverExecutesReorderedFavoriteOnPrivateBoardOnly() throws {
  let name = "local.qiqiao.drop-test." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let preferences = ShelfActions(defaults: defaults)
  preferences.move(.paths, by: 4)
  preferences.setSymbol("star", for: .paths)
  let model = Model(shelfActions: ShelfActions(defaults: defaults))
  try #require(model.shelfActions.favorites == [.duplicate, .zip, .paths])
  #expect(model.shelfActions.symbol(.paths) == "star")
  let original = model.deck.selected
  let receiver = FloatingShelfReceiver(model, id: original)
  let panel = NSPanel(contentRect: receiver.bounds, styleMask: [.borderless, .nonactivatingPanel],
                      backing: .buffered, defer: true)
  panel.isReleasedWhenClosed = false
  panel.contentView = receiver
  defer { panel.close() }
  try model.deck.create()
  let current = model.deck.selected
  let sample = ShelfDragSample()
  let output = NSPasteboard.withUniqueName()
  defer {
    sample.draggingPasteboard.releaseGlobally()
    output.releaseGlobally()
  }
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data([1, 9]).write(to: file)
  defer { try? FileManager.default.removeItem(at: file) }
  try #require(sample.draggingPasteboard.writeObjects([file as NSURL]))
  model.shelfActionRunner.services = .init(
    board: { output }, reveal: { _ in Issue.record("不应打开访达") },
    preview: { _ in Issue.record("不应打开预览") },
    choose: { _ in Issue.record("不应打开目录选择器"); return nil })
  let before = output.changeCount
  sample.draggingLocation = NSPoint(x: 94, y: 80)
  try #require(receiver.draggingEntered(sample) == .copy)
  sample.draggingLocation = NSPoint(x: 140, y: 23)
  try #require(receiver.draggingUpdated(sample) == .copy)
  #expect(receiver.hover.action == .paths)
  #expect(output.changeCount == before)
  try #require(receiver.performDragOperation(sample))
  #expect(output.string(forType: .string) == file.path)
  let written = output.changeCount
  #expect(!receiver.performDragOperation(sample))
  #expect(output.changeCount == written)
  #expect(model.deck.selected == current && model.deck.snapshot.files.isEmpty)
  #expect(try Data(contentsOf: file) == Data([1, 9]))
}

@Test @MainActor func floatingMixedDropHidesFileActionsAndKeepsOriginalTarget() async throws {
  let name = "local.qiqiao.mixed-drop." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let model = Model(shelfActions: ShelfActions(defaults: defaults))
  let target = model.deck.selected
  try model.deck.create()
  let selected = model.deck.selected
  let receiver = FloatingShelfReceiver(model, id: target)
  let panel = NSPanel(
    contentRect: receiver.bounds, styleMask: [.borderless, .nonactivatingPanel],
    backing: .buffered, defer: true)
  panel.isReleasedWhenClosed = false
  panel.contentView = receiver
  defer { panel.close() }
  receiver.actionRunner = { _, _, _ in
    Issue.record("混合拖入不应执行文件动作")
    return false
  }
  let sample = ShelfDragSample()
  let board = sample.draggingPasteboard
  defer { board.releaseGlobally() }
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data([4, 3]).write(to: file)
  defer { try? FileManager.default.removeItem(at: file) }
  let text = NSPasteboardItem()
  try #require(text.setString("混合收件", forType: .string))
  try #require(board.writeObjects([file as NSURL, text]))
  let version = board.changeCount
  sample.draggingLocation = NSPoint(x: 94, y: 71)
  try #require(receiver.draggingEntered(sample) == .copy)
  #expect(receiver.hover.contentOnly && !receiver.hover.armed)
  sample.draggingLocation = NSPoint(x: 48, y: 23)
  try #require(receiver.draggingUpdated(sample) == .copy)
  #expect(receiver.hover.action == nil && model.contentTask == nil)
  try #require(receiver.performDragOperation(sample))
  #expect(!receiver.hover.contentOnly && !receiver.hover.active)
  #expect(!receiver.performDragOperation(sample))
  let task = try #require(model.contentTask)
  await task.value
  #expect(board.changeCount == version)
  #expect(model.deck.selected == selected && model.shelf.urls.isEmpty)
  let page = try #require(model.deck.pages.first { $0.id == target })
  try #require(page.shelf.urls.count == 2)
  #expect(page.shelf.urls.contains(file.standardizedFileURL))
  #expect(page.shelf.accesses.values.compactMap(\.content) == [.text("混合收件")])
  #expect(receiver.hover.feedback.contains("已加入 2 项"))
  #expect(try Data(contentsOf: file) == Data([4, 3]))
}

@Test @MainActor func shelfInternalActionDoesNotConsumeOutgoingFile() {
  let model = Model()
  let file = URL(fileURLWithPath: "/example/keep")
  model.shelf = Shelf(urls: [file])
  let handle = ShelfDrag.Handle()
  handle.onDrag = ShelfDrag(model: model, origin: model.deck.selected, urls: [file], accesses: [:]).onDrag
  let sample = ShelfDragSample()
  defer { sample.draggingPasteboard.releaseGlobally() }
  sample.draggingSource = handle
  handle.begin(sample.draggingSequenceNumber)
  ShelfDrag.Handle.markInternalDrop(sample)
  handle.end(sample.draggingSequenceNumber, operation: .copy)
  #expect(model.shelf.urls == [file])
  handle.begin(2)
  handle.end(2, operation: .copy)
  #expect(model.shelf.urls.isEmpty)
}
