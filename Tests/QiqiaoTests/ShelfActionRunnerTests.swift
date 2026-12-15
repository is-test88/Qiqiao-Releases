import AppKit
import Testing

@testable import Qiqiao

@MainActor private final class ActionFixture {
  let model = Model()
  let board = NSPasteboard.withUniqueName()
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var files: [URL] = []
  var responses: [String] = []
  var revealed: [[URL]] = []
  var previews: [[URL]] = []
  var requested: [ShelfAction] = []
  var target: URL?

  init() throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    for name in ["first.txt", "第二 项.txt", "other.txt"] {
      let file = root.appendingPathComponent(name)
      try Data(name.utf8).write(to: file)
      files.append(file)
    }
    model.shelf = Shelf(urls: [files[2]])
    model.shelfActionRunner.services = .init(
      board: { [unowned self] in board },
      reveal: { [unowned self] in revealed.append($0) },
      preview: { [unowned self] in previews.append($0) },
      choose: { [unowned self] action in
        requested.append(action)
        return target
      })
  }

  func clean() {
    model.shelfActionRunner.stop()
    board.releaseGlobally()
    try? FileManager.default.removeItem(at: root)
  }

  func run(_ action: ShelfAction, _ urls: [URL]) -> Bool {
    model.runShelfAction(action, urls: urls) { [weak self] in self?.responses.append($0) }
  }
}

@Test @MainActor func shelfActionCopyUsesOnlyRequestedURLsAndKeepsUndo() throws {
  let fixture = try ActionFixture()
  defer { fixture.clean() }
  let model = fixture.model
  let first = model.deck.selected
  try model.deck.create()
  let second = model.deck.selected
  try model.deck.select(first)
  try model.deck.transfer([fixture.files[2]], to: second, copy: true)
  let revision = model.deck.fileRevision
  let requested = [fixture.files[1], fixture.files[0]]
  #expect(fixture.run(.copy, requested))
  #expect(try ShelfIntake.files(from: fixture.board) == requested)
  #expect(fixture.run(.paths, requested))
  #expect(fixture.board.string(forType: .string) == requested.map(\.path).joined(separator: "\n"))
  #expect(model.deck.selected == first && model.deck.fileRevision == revision && model.deck.canUndo)
  try model.deck.undo()
  #expect(model.deck.pages.last?.shelf.urls.isEmpty == true)
}

@Test @MainActor func shelfActionInvalidInputDoesNotChangePasteboardOrRequestUI() throws {
  let fixture = try ActionFixture()
  defer { fixture.clean() }
  let old = fixture.board.changeCount
  let foreign = try #require(URL(string: "file://example.invalid/example"))
  let missing = fixture.root.appendingPathComponent("missing.txt")
  for action in ShelfAction.allCases {
    for invalid in [[], [fixture.files[0], missing], [foreign]] {
      #expect(!fixture.run(action, invalid))
    }
  }
  fixture.model.busy = true
  #expect(!fixture.run(.paths, fixture.files))
  #expect(fixture.board.changeCount == old && !fixture.model.shelfActionRunner.busy)
  #expect(fixture.requested.isEmpty && fixture.previews.isEmpty && fixture.revealed.isEmpty)
}

@Test @MainActor func shelfActionDefersPresentationAndCanRestartAfterCancellation() async throws {
  let fixture = try ActionFixture()
  defer { fixture.clean() }
  let runner = fixture.model.shelfActionRunner
  let request = [fixture.files[1], fixture.files[0]]
  #expect(fixture.run(.duplicate, request))
  #expect(runner.busy && fixture.requested.isEmpty)
  #expect(!fixture.run(.zip, request))
  runner.stop()
  await runner.wait()
  #expect(!runner.busy && fixture.requested.isEmpty)
  #expect(fixture.run(.duplicate, request))
  await runner.wait()
  #expect(fixture.responses.last == "已取消")
  #expect(fixture.run(.preview, request))
  #expect(fixture.previews.isEmpty)
  await runner.wait()
  #expect(fixture.previews == [request])
  #expect(fixture.run(.reveal, request))
  #expect(fixture.revealed.isEmpty)
  await runner.wait()
  #expect(fixture.revealed == [request])
  #expect(fixture.model.shelf.urls == [fixture.files[2]])
}

@Test @MainActor func shelfActionChecksReplacementAfterChooserAndRefusesCollisions() async throws {
  let fixture = try ActionFixture()
  defer { fixture.clean() }
  let runner = fixture.model.shelfActionRunner
  let fm = FileManager.default
  let folder = fixture.root.appendingPathComponent("out", isDirectory: true)
  try fm.createDirectory(at: folder, withIntermediateDirectories: false)
  let source = fixture.files[0]
  let other = fixture.files[1]
  let kept = folder.appendingPathComponent(other.lastPathComponent)
  try Data([17]).write(to: kept)
  fixture.target = folder
  #expect(fixture.run(.duplicate, [source, other]))
  await runner.wait()
  #expect(fixture.responses.last?.contains("重名") == true)
  #expect(try Data(contentsOf: kept) == Data([17]))
  #expect(try fm.contentsOfDirectory(atPath: folder.path) == [other.lastPathComponent])
  #expect(fixture.run(.zip, [source]))
  await runner.wait()
  #expect(fixture.responses.last?.contains("重名") == true)
  runner.services.choose = { _ in
    do { try Data([8]).write(to: source, options: .atomic) } catch { Issue.record("替换测试文件失败") }
    return folder
  }
  #expect(fixture.run(.duplicate, [source]))
  await runner.wait()
  #expect(fixture.responses.last?.contains("变化") == true)
  #expect(!fm.fileExists(atPath: folder.appendingPathComponent(source.lastPathComponent).path))
  #expect(fixture.model.shelf.urls == [fixture.files[2]])
}

@Test @MainActor func shelfActionSuspendDistinguishesChooserFromConfirmedWrite() async throws {
  let fixture = try ActionFixture()
  defer { fixture.clean() }
  let runner = fixture.model.shelfActionRunner
  let folder = fixture.root.appendingPathComponent("copies", isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  let files = try (0..<64).map { i in
    let url = fixture.root.appendingPathComponent("doc-\(i).txt")
    try Data([UInt8(i)]).write(to: url)
    return url
  }
  fixture.target = folder
  try #require(fixture.run(.duplicate, files))
  runner.suspend()
  await runner.wait()
  #expect(fixture.requested.isEmpty)
  #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
  runner.services.choose = { [weak runner] _ in
    Task { @MainActor in
      // This runs when the main actor yields to the file worker.
      runner?.suspend()
    }
    return folder
  }
  try #require(fixture.run(.duplicate, files))
  await runner.wait()
  #expect(!runner.busy && !runner.writing)
  #expect(runner.lastResult == "已复制 64 项到文件夹")
  #expect(fixture.responses.last == runner.lastResult)
  for (i, url) in files.enumerated() {
    #expect(try Data(contentsOf: folder.appendingPathComponent(url.lastPathComponent)) == Data([UInt8(i)]))
  }
}

@Test @MainActor func shelfActionPreflightsDanglingDestinationBeforeCopyingAnyFile() async throws {
  let fixture = try ActionFixture()
  defer { fixture.clean() }
  let fm = FileManager.default
  let folder = fixture.root.appendingPathComponent("输出", isDirectory: true)
  try fm.createDirectory(at: folder, withIntermediateDirectories: false)
  let link = folder.appendingPathComponent(fixture.files[1].lastPathComponent)
  let absent = fixture.root.appendingPathComponent("缺失")
  try fm.createSymbolicLink(at: link, withDestinationURL: absent)
  fixture.target = folder
  try #require(fixture.run(.duplicate, fixture.files))
  await fixture.model.shelfActionRunner.wait()
  #expect(fixture.responses.last?.contains("重名") == true)
  #expect(try fm.contentsOfDirectory(atPath: folder.path) == [link.lastPathComponent])
  #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == absent.path)
  #expect(!fm.fileExists(atPath: absent.path))
}

@Test @MainActor func shelfOutputNeedsOptInAndAnExplicitNonStaleAction() async throws {
  let f = try ActionFixture()
  defer { f.clean() }
  let runner = f.model.shelfActionRunner
  let dir = f.root.appendingPathComponent("成品", isDirectory: true)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
  f.target = dir
  try #require(f.run(.duplicate, [f.files[0]]))
  await runner.wait()
  #expect(runner.shortcut == nil)
  runner.services.chooseCopy = { (dir, true) }
  try #require(f.run(.duplicate, [f.files[0]]))
  await runner.wait()
  #expect(runner.shortcut == nil)
  try #require(f.run(.duplicate, [f.files[1]]))
  await runner.wait()
  let pinned = try #require(runner.shortcut)
  #expect(pinned.name == "成品" && pinned.path == dir.path)
  #expect(ShelfActionRunner().shortcut == nil)
  runner.services.chooseCopy = { nil }
  try #require(f.run(.duplicate, [f.files[2]]))
  await runner.wait()
  #expect(runner.shortcut?.id == pinned.id && f.responses.last == "已取消")
  let target = dir.appendingPathComponent(f.files[2].lastPathComponent)
  #expect(!FileManager.default.fileExists(atPath: target.path))
  let revision = f.model.deck.fileRevision
  let before = f.board.changeCount
  try #require(f.model.runShelfAction(.duplicate, urls: [f.files[2]], outputID: pinned.id) { _ in })
  await runner.wait()
  #expect(try Data(contentsOf: target) == Data(contentsOf: f.files[2]))
  #expect(f.model.deck.fileRevision == revision && f.board.changeCount == before)
  #expect(!runner.lastResult.contains("成品"))
  runner.forgetOutput(pinned.id)
  #expect(runner.shortcut == nil)
  #expect(!f.model.runShelfAction(.duplicate, urls: [f.files[2]], outputID: pinned.id) { _ in })
  #expect(try Data(contentsOf: target) == Data(contentsOf: f.files[2]))
}

@Test(arguments: ["replace", "suspend", "forget", "switch", "duringWrite"])
@MainActor func shelfOutputStaleGrantsNeverRetargetOrReturn(change: String) async throws {
  let f = try ActionFixture()
  defer { f.clean() }
  let runner = f.model.shelfActionRunner
  let old = f.root.appendingPathComponent("one", isDirectory: true)
  let other = f.root.appendingPathComponent("two", isDirectory: true)
  let fm = FileManager.default
  try fm.createDirectory(at: old, withIntermediateDirectories: false)
  runner.services.chooseCopy = { [weak runner] in
    if change == "duringWrite" { Task { @MainActor in runner?.suspend() } }
    return (old, true)
  }
  try #require(f.run(.duplicate, [f.files[0]]))
  await runner.wait()
  if change == "duringWrite" {
    #expect(runner.shortcut == nil)
    #expect(try Data(contentsOf: old.appendingPathComponent("first.txt")) == Data(contentsOf: f.files[0]))
    return
  }
  let id = try #require(runner.shortcut?.id)
  if change == "switch" {
    try fm.createDirectory(at: other, withIntermediateDirectories: false)
    runner.services.chooseCopy = { (other, true) }
    try #require(f.run(.duplicate, [f.files[1]]))
    await runner.wait()
    runner.forgetOutput(id)
    #expect(runner.shortcut?.path == other.path)
    #expect(!f.model.runShelfAction(.duplicate, urls: [f.files[2]], outputID: id) { _ in })
  } else {
    if change == "replace" {
      try fm.moveItem(at: old, to: other)
      try fm.createDirectory(at: old, withIntermediateDirectories: false)
    }
    try #require(f.model.runShelfAction(.duplicate, urls: [f.files[2]], outputID: id) { _ in })
    if change == "suspend" { runner.suspend() }
    if change == "forget" { runner.forgetOutput(id) }
    await runner.wait()
    #expect(runner.shortcut == nil)
  }
  for dir in [old, other] {
    #expect(!fm.fileExists(atPath: dir.appendingPathComponent(f.files[2].lastPathComponent).path))
  }
}

@Test @MainActor func shelfActionCloudWaitResumesOriginalBatch() async throws {
  let f = try ActionFixture()
  defer { f.clean() }
  let runner = f.model.shelfActionRunner
  let folder = f.root.appendingPathComponent("out")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  f.target = folder
  let files = Array(f.files.prefix(2))
  var downloads: [[URL]] = []
  runner.services.inspectCloud = { _ in downloads.isEmpty ? .init(iCloud: [files[1]]) : .init() }
  runner.services.presentCloud = { wait in
    #expect(wait.total == 2 && wait.pending.count == 1 && downloads.isEmpty)
    wait.confirm()
    return nil
  }
  runner.services.download = { [unowned runner, unowned f] urls in
    #expect(f.requested.isEmpty && !runner.writing)
    downloads.append(urls)
  }
  try #require(f.run(.duplicate, files))
  await runner.wait()
  #expect(downloads == [[files[1]]] && f.requested == [.duplicate])
  #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == files.map(\.lastPathComponent).sorted())
}

@Test @MainActor func shelfActionCloudCancelAndReplacementStopBeforeZIP() async throws {
  let f = try ActionFixture()
  defer { f.clean() }
  let runner = f.model.shelfActionRunner
  let file = f.files[0]
  var ready = false
  runner.services.inspectCloud = { _ in ready ? .init() : .init(iCloud: [file]) }
  runner.services.presentCloud = { wait in wait.cancel(); return nil }
  runner.services.download = { _ in Issue.record("取消后不应请求下载") }
  try #require(f.run(.zip, [file]))
  await runner.wait()
  #expect(f.requested.isEmpty && !runner.busy && runner.lastResult.contains("取消"))
  runner.services.presentCloud = { wait in wait.confirm(); return nil }
  runner.services.download = { _ in
    try Data([17]).write(to: file, options: .atomic)
    ready = true
  }
  try #require(f.run(.zip, [file]))
  await runner.wait()
  #expect(f.requested.isEmpty && !runner.busy && runner.lastResult.contains("变化"))
}
