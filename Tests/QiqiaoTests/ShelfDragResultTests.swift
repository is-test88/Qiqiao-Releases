import AppKit
import Testing

@testable import Qiqiao

@Test @MainActor func shelfDragResultStaysWithOriginalShelf() {
  let handle = ShelfDrag.Handle()
  var first: [NSDragOperation] = []
  var next: [NSDragOperation] = []
  handle.onDrag = { dragging, operation in
    #expect(dragging == first.isEmpty)
    first.append(operation)
  }
  handle.begin(7)
  handle.onDrag = { dragging, operation in
    #expect(dragging == next.isEmpty)
    next.append(operation)
  }
  handle.begin(7)
  handle.end(7, operation: [])
  handle.end(7, operation: .copy)
  handle.begin(8)
  handle.end(7, operation: .copy)
  #expect(first == [[], []])
  #expect(next == [[]])
  handle.end(8, operation: .copy)
  #expect(next == [[], .copy])
}

@Test @MainActor func shelfDragResultClearsBeforeCallingBack() {
  let handle = ShelfDrag.Handle()
  var events: [Bool] = []
  handle.onDrag = { [weak handle] dragging, _ in
    events.append(dragging)
    if !dragging && events.count == 2 { handle?.begin(11) }
  }
  handle.end(10, operation: .copy)
  handle.begin(10)
  handle.end(10, operation: .copy)
  handle.end(11, operation: [])
  #expect(events == [true, false, true, false])
  _ = ShelfDrag(urls: [])
  _ = ShelfDrag(urls: [], onDrag: { _, _ in })
}

@Test @MainActor func shelfDragResultCancelsPressIfFilesChange() throws {
  _ = NSApplication.shared
  let handle = ShelfDrag.Handle(frame: NSRect(x: 0, y: 0, width: 60, height: 60))
  var clicks = 0
  handle.onClick = { clicks += 1 }
  func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: 20, y: 20),
      modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
      eventNumber: 1, clickCount: 1, pressure: 1))
  }
  handle.urls = [URL(fileURLWithPath: "/example/a")]
  handle.mouseDown(with: try mouse(.leftMouseDown))
  handle.urls = [URL(fileURLWithPath: "/example/b")]
  handle.mouseUp(with: try mouse(.leftMouseUp))
  #expect(clicks == 0)
  handle.mouseDown(with: try mouse(.leftMouseDown))
  handle.mouseDragged(with: try mouse(.leftMouseDragged))
  handle.mouseUp(with: try mouse(.leftMouseUp))
  #expect(clicks == 1)
}

@Test @MainActor func shelfDragConsumesOnlyDeliveredFilesAndKeepsOriginals() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: dir) }
  let files = ["one", "two", "three"].map { dir.appendingPathComponent($0).standardizedFileURL }
  for file in files { try Data([42]).write(to: file) }
  let model = Model()
  try #require(model.deck.shelf.insert(files) == 3)
  let origin = model.deck.selected
  let handle = ShelfDrag.Handle()
  handle.onDrag = ShelfDrag(model: model, origin: origin, urls: [files[1]],
    accesses: model.shelf.accesses).onDrag
  let revision = model.deck.fileRevision
  for op: NSDragOperation in [[], .delete, .generic, .move] {
    handle.begin(1)
    handle.end(1, operation: op)
    #expect(model.deck.fileRevision == revision)
    #expect(model.shelf.urls == files)
  }
  handle.begin(2)
  try model.deck.create()
  let current = model.deck.selected
  handle.onDrag = { _, _ in Issue.record("结束回调不应落到新架") }
  handle.end(2, operation: .copy)
  #expect(model.deck.selected == current)
  #expect(model.deck.pages.first?.shelf.urls == [files[0], files[2]])
  #expect(model.deck.fileRevision != revision)
  try model.deck.select(origin)
  handle.onDrag = ShelfDrag(model: model, origin: origin, urls: model.shelf.urls,
    accesses: model.shelf.accesses).onDrag
  handle.begin(3)
  handle.end(3, operation: .copy)
  #expect(model.shelf.urls.isEmpty && model.shelf.accesses.isEmpty)
  for file in files { #expect(try Data(contentsOf: file) == Data([42])) }
}

@Test @MainActor func shelfDragSkipsReplacedReferencesAndTemporaryContents() throws {
  let item = try ShelfAccess.materialize(.text("留给接收方读取"))
  let url = URL(fileURLWithPath: "/example/file")
  var deck = ShelfDeck()
  let origin = deck.selected
  deck.shelf = Shelf(urls: [url])
  let old = deck.fileRevision
  deck.shelf = Shelf()
  deck.shelf = Shelf(urls: [url, item.url], accesses: [item.url: item.access])
  let revision = deck.fileRevision
  deck.finishFileDrag(from: origin, revision: old, urls: [url])
  deck.finishFileDrag(from: origin, revision: revision, urls: [])
  #expect(deck.shelf.urls == [url, item.url])
  deck.finishFileDrag(from: origin, revision: revision, urls: [url, item.url])
  #expect(deck.shelf.urls == [item.url])
  #expect(deck.shelf.accesses[item.url] === item.access)
}

@Test @MainActor func shelfOnlyRetractsAfterLastConfirmedFileDrag() throws {
  let model = Model()
  let a = URL(fileURLWithPath: "/synthetic/a")
  let b = URL(fileURLWithPath: "/synthetic/b")
  model.shelf = Shelf(urls: [a, b])
  let id = model.deck.selected
  let lifecycle = ShelfRetraction()
  let suite = "local.qiqiao.dragEnd." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let policy = ShelfAutoHide(defaults: defaults)
  var hidden = 0
  lifecycle.hide = { hidden += 1 }
  func drag(_ file: URL, _ result: NSDragOperation) {
    lifecycle.update(.init(model.deck.current, policy))
    let handle = ShelfDrag.Handle()
    handle.onDrag = ShelfDrag(model: model, origin: id, urls: [file], accesses: [:],
      onDrag: lifecycle.drag).onDrag
    handle.begin(1)
    handle.end(1, operation: result)
  }
  drag(a, .copy)
  #expect(model.shelf.urls == [b] && hidden == 0)
  drag(b, [])
  #expect(model.shelf.urls == [b] && hidden == 0)
  drag(b, .copy)
  #expect(model.shelf.urls.isEmpty && hidden == 1)
  model.shelf = Shelf(urls: [a])
  model.deck.togglePin(id)
  drag(a, .copy)
  #expect(model.shelf.urls.isEmpty && hidden == 1)
}

@Test @MainActor func removedReferenceStaysOutAfterShelfRestore() throws {
  let file = URL(fileURLWithPath: "/example/report.png")
  var deck = ShelfDeck()
  deck.shelf = Shelf(urls: [file])
  let first = deck.selected
  try deck.create()
  deck.shelf = Shelf(urls: [file])
  let revision = deck.fileRevision
  deck.removeReference(file, from: first, revision: revision)
  #expect(deck.shelf.urls == [file])
  var restored = try ShelfDeck(restoring: deck.snapshotForStorage(includingContent: false))
  try restored.select(first)
  #expect(restored.shelf.urls.isEmpty)
  restored.shelf = Shelf(urls: [file])
  restored.removeReference(file, from: first, revision: revision)
  #expect(restored.shelf.urls == [file])
  restored.removeReference(file, from: first, revision: restored.fileRevision)
  #expect(try ShelfDeck(restoring: restored.snapshotForStorage(includingContent: true)).shelf.urls.isEmpty)
}
