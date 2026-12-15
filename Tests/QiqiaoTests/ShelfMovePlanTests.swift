import Foundation
import Testing

@testable import Qiqiao

@Test func relocationNameMustBeASingleFileComponent() throws {
  let parent = FileManager.default.temporaryDirectory
  for invalid in ["", " ", ".", "..", "../cross", "/bad", "x:y", "a\nb", "z\u{0}x", String(repeating: "文", count: 86)] {
    #expect(throws: ShelfMovePlan.Failure.invalid) {
      try ShelfMovePlan.destination(parent, name: invalid)
    }
  }
  #expect(try ShelfMovePlan.destination(parent, name: "周报 #1%.txt").lastPathComponent == "周报 #1%.txt")
}

@Test @MainActor func relocationRunnerBindsConfirmationToPageSourceAndDirectory() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  let target = root.appendingPathComponent("目标", isDirectory: true)
  try fm.createDirectory(at: target, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }
  let source = root.appendingPathComponent("原件.txt")
  let destination = target.appendingPathComponent("新名称.txt")
  let content = Data("文稿".utf8)
  try content.write(to: source)
  let model = Model()
  model.shelf = Shelf(urls: [source])
  let runner = model.shelfActionRunner
  var selection: [URL] = []
  var confirms = 0
  func run(_ confirm: @escaping () -> String?) async {
    let dialogs = ShelfMoveDialogs(
      folder: { _ in target }, authorize: { _ in Issue.record("unexpected grant"); return nil },
      confirm: { _, _, _ in confirms += 1; return confirm() })
    runner.relocate(source, on: model.deck.selected, model: model, moving: true, dialogs: dialogs) {
      selection.append($0)
    }
    await runner.wait()
    #expect(!runner.busy && !runner.writing)
  }
  await run { nil }
  await run {
    model.shelf = Shelf(urls: [source])
    return destination.lastPathComponent
  }
  await run {
    do {
      try fm.moveItem(at: target, to: root.appendingPathComponent("old"))
      try fm.createDirectory(at: target, withIntermediateDirectories: false)
    } catch { Issue.record("fixture replacement failed") }
    return destination.lastPathComponent
  }
  #expect(confirms == 3 && selection.isEmpty)
  #expect(try Data(contentsOf: source) == content)
  #expect(!fm.fileExists(atPath: destination.path))
  await run { destination.lastPathComponent }
  #expect(selection == [destination])
  #expect(model.shelf.urls == [destination])
  #expect(try Data(contentsOf: destination) == content)
  #expect(!fm.fileExists(atPath: source.path))
}

@Test @MainActor func relocationRunnerDoesNotMoveAnEditedOriginal() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try fm.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: root) }
  let original = root.appendingPathComponent("a")
  try Data([1]).write(to: original)
  let model = Model()
  model.shelf = Shelf(urls: [original])
  let dialogs = ShelfMoveDialogs(folder: { _ in Issue.record("unexpected folder"); return nil },
    authorize: { _ in nil }, confirm: { _, _, _ in
      try? Data([2, 3]).write(to: original, options: .atomic)
      return "b"
    })
  model.shelfActionRunner.relocate(original, on: model.deck.selected, model: model, moving: false,
    dialogs: dialogs) { _ in Issue.record("unexpected change") }
  await model.shelfActionRunner.wait()
  #expect(try Data(contentsOf: original) == Data([2, 3]))
  #expect(!fm.fileExists(atPath: root.appendingPathComponent("b").path))
  #expect(model.shelf.urls == [original])
}
