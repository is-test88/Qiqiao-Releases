import AppKit
import Testing

@testable import Qiqiao

@Test func shelfDestinationsUseOnlyCommonApplicationsInFirstFileOrder() throws {
  let files = ["b", "a", "c"].map { URL(fileURLWithPath: "/synthetic/" + $0) }
  let shelf = Shelf(urls: files)
  let requested = shelf.chosen([files[2], files[0]])
  let batch = try #require(ShelfDestination(requested, shelf: shelf))
  #expect(batch.files == [files[0], files[2]])
  let apps = ["first", "second", "third"].map { URL(fileURLWithPath: "/synthetic/" + $0) }
  let handlers = batch.applications { file in
    file == files[0] ? [apps[1], apps[0], apps[1], apps[2]] : [apps[2], apps[1]]
  }
  #expect(handlers == [apps[1], apps[2]])
  #expect(batch.applications { $0 == files[0] ? [apps[0]] : [apps[1]] }.isEmpty)
}

@Test func shelfDestinationsNeverSubstituteOrExpandUnavailableTargets() throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("样例.txt")
  try Data("sample".utf8).write(to: file)
  var shelf = Shelf(urls: [file, folder])
  let batch = try #require(ShelfDestination(shelf.urls, shelf: shelf))
  #expect(batch.readable())
  #expect(ShelfDestination([], shelf: shelf) == nil)
  #expect(batch.stillAvailable(in: shelf))
  shelf.missing.insert(file)
  #expect(!batch.stillAvailable(in: shelf))
  #expect(ShelfDestination(batch.files, shelf: shelf) == nil)
  shelf.missing.remove(file)
  shelf.urls.removeFirst()
  #expect(!batch.stillAvailable(in: shelf))
  #expect(ShelfDestination(batch.files, shelf: shelf) == nil)
  try FileManager.default.removeItem(at: file)
  #expect(!batch.readable())
}

@Test func shelfShareUsesSystemComposers() {
  #expect(ShelfShare.airDrop.service == .sendViaAirDrop)
  #expect(ShelfShare.mail.service == .composeEmail)
  #expect(ShelfShare.messages.service == .composeMessage)
}

@Test func shelfDestinationRejectsReadableReplacementAtSamePath() throws {
  let fm = FileManager.default
  let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try fm.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: folder) }
  let original = folder.appendingPathComponent("待打开.txt")
  let retained = folder.appendingPathComponent("原件.txt")
  let second = folder.appendingPathComponent("保留.txt")
  try Data("old".utf8).write(to: original)
  try Data("other".utf8).write(to: second)
  let shelf = Shelf(urls: [second, original])
  let batch = try #require(ShelfDestination(shelf.urls, shelf: shelf))
  #expect(batch.readable())
  try fm.moveItem(at: original, to: retained)
  try Data("new".utf8).write(to: original)
  #expect(fm.isReadableFile(atPath: original.path))
  #expect(!batch.stillAvailable(in: shelf))
  #expect(!batch.readable())
  let replacement = try #require(ShelfDestination(shelf.urls, shelf: shelf))
  #expect(replacement.readable())
  try fm.removeItem(at: original)
  try fm.moveItem(at: retained, to: original)
  #expect(batch.readable())
  #expect(!replacement.readable())
}

@Test func shelfDestinationCannotBecomeValidWhenMissingFileAppears() throws {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let shelf = Shelf(urls: [file])
  let batch = try #require(ShelfDestination([file], shelf: shelf))
  #expect(!batch.readable())
  try Data("new".utf8).write(to: file)
  defer { try? FileManager.default.removeItem(at: file) }
  #expect(!batch.readable())
}

@MainActor @Test func shelfDestinationRejectsReturnToOriginalPageDuringChooser() throws {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data("sample".utf8).write(to: file)
  defer { try? FileManager.default.removeItem(at: file) }
  let model = Model()
  model.shelf = Shelf(urls: [file])
  let page = model.deck.selected
  let revision = model.shelfSelectionRevision
  let batch = try #require(ShelfDestination([file], shelf: model.shelf))
  #expect(batch.isCurrent(in: model, revision: revision))
  try model.deck.create()
  try model.deck.select(page)
  #expect(batch.stillAvailable(in: model.shelf))
  #expect(!batch.isCurrent(in: model, revision: revision))
}

@MainActor @Test func shelfMenuRejectsOldPageAndChangedBatchBeforeServiceLookup() throws {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data("sample".utf8).write(to: file)
  defer { try? FileManager.default.removeItem(at: file) }
  let model = Model()
  model.shelf = Shelf(urls: [file])
  let origin = model.deck.selected
  func request() -> ShelfMenuRequest {
    ShelfMenuRequest(model: model, origin: origin, selection: [file])
  }
  func reject(_ command: ShelfMenuRequest, pending: Bool = false) {
    model.shareFiles(command, via: .airDrop, pending: pending, lookup: { _ in
      Issue.record("A stale menu reached the service lookup")
      return nil
    }, perform: { _, _ in Issue.record("Unexpected share") })
    command.export(in: model, pending: pending, output: .pdf)
    #expect(model.shelfSharing == nil && !model.imageJob.active)
  }
  let first = request()
  try model.deck.create()
  model.shelf = Shelf(urls: [file])
  reject(first)
  try model.deck.select(origin)
  reject(first)
  let changed = request()
  model.shelf = Shelf(urls: [file])
  reject(changed)
  reject(request(), pending: true)
  model.settings = true
  reject(request())
  model.settings = false
  let fresh = request()
  fresh.export(in: model, pending: false, output: .pdf)
  #expect(model.imageJob.inputs == [file])
  model.imageJob.close()
  model.shelf.missing.insert(file)
  #expect(request().files.isEmpty)
  reject(request())
}

@MainActor @Test func shelfShareBindsReceiptToServiceAndSession() throws {
  let files = ["a", "b", "c"].map { _ in FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
  defer { for file in files { try? FileManager.default.removeItem(at: file) } }
  for file in files { try Data("sample".utf8).write(to: file) }
  let model = Model()
  model.shelf = Shelf(urls: files)
  let request = ShelfMenuRequest(model: model, origin: model.deck.selected,
    selection: [files[2], files[0]], clicked: files[2])
  let service = NSSharingService(title: "样例", image: NSImage(size: NSSize(width: 8, height: 8)),
    alternateImage: nil, handler: { Issue.record("Must never send") })
  var handoffs: [[URL]] = []
  func start() {
    model.shareFiles(request, via: .mail, pending: false, lookup: { name in
      #expect(name == .composeEmail)
      return service
    }, perform: { _, urls in handoffs.append(urls) })
  }
  start()
  let first = try #require(model.shelfSharing)
  #expect(first.progress.contains("邮件") && first.progress.contains("2 项"))
  let ordered = [files[0], files[2]]
  #expect(handoffs == [ordered])
  start()
  #expect(handoffs.count == 1 && model.shelfSharing === first)
  first.sharingService(service, didFailToShareItems: ordered, error: CocoaError(.userCancelled))
  #expect(model.shelfSharing == nil && service.delegate == nil && model.note == "已取消分享")
  start()
  let second = try #require(model.shelfSharing)
  first.sharingService(service, didShareItems: ordered)
  let other = NSSharingService(title: "另一服务", image: service.image, alternateImage: nil, handler: {})
  second.sharingService(other, didShareItems: ordered)
  #expect(model.note == "已取消分享" && service.delegate === second)
  start()
  #expect(handoffs.count == 2 && model.shelfSharing === second)
  second.sharingService(service, didShareItems: ordered)
  #expect(model.shelfSharing == nil && model.note.contains("请检查是否送达"))
  start()
  let last = try #require(model.shelfSharing)
  last.sharingService(service, didFailToShareItems: ordered, error: CocoaError(.fileReadUnknown))
  #expect(model.shelfSharing == nil && model.note.contains("分享未完成"))
  #expect(handoffs == [ordered, ordered, ordered] && model.shelf.urls == files)
  #expect(model.shareReceipts.count == 3)
  #expect(model.shareReceipts.allSatisfy { $0.count == 2 && $0.channel == "邮件" })
  #expect(model.shareReceipts.last?.message == "已取消分享")
}

@MainActor @Test func shelfShareChecksAfterDiscoveryAndDoesNotFallBack() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appendingPathComponent("文件")
  let original = dir.appendingPathComponent("原件")
  try Data("sample".utf8).write(to: file)
  let model = Model()
  model.shelf = Shelf(urls: [file])
  let request = ShelfMenuRequest(model: model, origin: model.deck.selected, selection: [])
  let service = NSSharingService(title: "样例", image: NSImage(size: NSSize(width: 8, height: 8)),
    alternateImage: nil, handler: {})
  var lookups = 0
  for scenario in ["missing", "replacement", "return"] {
    model.shareFiles(request, via: .messages, pending: false, lookup: { _ in
      lookups += 1
      do {
        switch scenario {
        case "missing": return nil
        case "replacement":
          try FileManager.default.moveItem(at: file, to: original)
          try Data("new".utf8).write(to: file)
        default:
          try model.deck.create()
          try model.deck.select(request.origin)
        }
      } catch { Issue.record(error) }
      return service
    }, perform: { _, _ in Issue.record("Must never send") })
    #expect(model.shelfSharing == nil && service.delegate == nil)
    #expect(model.note.contains(scenario == "missing" ? "信息不可用" : "变化"))
  }
  #expect(lookups == 3)
  #expect(try Data(contentsOf: original) == Data("sample".utf8))
}
