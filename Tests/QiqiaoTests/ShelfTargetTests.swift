import AppKit
import Testing

@testable import Qiqiao

@Test func floatPlacementStaysInsideOffsetScreenAndAvoidsPointer() {
  let bounds = CGRect(x: -1920, y: -270, width: 1920, height: 1024)
  for p in [CGPoint(x: -1919, y: -270), CGPoint(x: -1, y: 753), CGPoint(x: -860, y: 220)] {
    var frames = [CGRect]()
    for _ in 0..<3 {
      let next = ShelfPlacement.nearby(p, in: bounds, avoiding: frames)
      #expect(bounds.contains(next))
      #expect(!next.contains(p))
      #expect(!frames.contains { $0.intersects(next) })
      frames.append(next)
    }
  }
  let recovered = ShelfPlacement.fit(CGPoint(x: 1800, y: -1500), in: bounds)
  #expect(bounds.contains(recovered))
}

@Test @MainActor func floatingIntakeStaysOnSourceAndRejectsRetiredTarget() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let model = Model()
  let id = model.deck.selected
  try model.deck.create()
  let current = model.deck.selected
  model.tab = .paste
  model.query = "文本"
  #expect(model.add([root], to: .page(id), activate: false))
  #expect(model.deck.selected == current && model.shelf.urls.isEmpty)
  #expect(model.deck.pages.first?.shelf.urls == [root.standardizedFileURL])
  #expect(model.tab == .paste && model.query == "文本")
  try model.deck.select(id)
  try model.deck.close()
  let before = model.deck.snapshot
  #expect(!model.add([root], to: .page(id), activate: false))
  #expect(model.deck.selected == current && model.deck.snapshot.layout == before.layout)
  #expect(model.shelf.urls.isEmpty && model.deck.canReopen)
  try model.deck.reopen()
  #expect(model.shelf.urls == [root.standardizedFileURL])
}

@Test @MainActor func newShelfRejectsEmptyUnavailableForeignAndBusyInput() throws {
  let model = Model()
  model.tab = .capture
  let id = model.deck.selected
  let root = FileManager.default.temporaryDirectory
  let remote = try #require(URL(string: "file://other-host/tmp/sample"))
  for urls in [[], [root.appendingPathComponent(UUID().uuidString)], [root, remote]] {
    #expect(!model.add(urls, to: .new))
    #expect(model.deck.selected == id && model.deck.pages.count == 1)
  }
  model.editingShelfName = true
  #expect(!model.add([root], to: .new))
  #expect(model.tab == .capture && model.deck.selected == id)
  model.editingShelfName = false
  for _ in 1..<ShelfDeck.maxPages { try model.deck.create() }
  let before = model.deck.snapshot.layout
  #expect(!model.add([root], to: .new))
  #expect(model.deck.snapshot.layout == before)
}
