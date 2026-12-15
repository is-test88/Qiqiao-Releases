import AppKit
import Testing

@testable import Qiqiao

@Test @MainActor func finderShelfServicesExposeBothFileSelectors() throws {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  let plist = try Data(contentsOf: root.appendingPathComponent("Store/Info.plist"))
  let info = try #require(
    PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any])
  let services = try #require(info["NSServices"] as? [[String: Any]])
  let expected = [
    "加入七巧暂存架": #selector(Host.addFilesToShelf(_:userData:error:)),
    "用七巧新建暂存架": #selector(Host.newShelfWithFiles(_:userData:error:)),
  ]
  for (name, selector) in expected {
    let matches = services.filter { ($0["NSMenuItem"] as? [String: String])?["default"] == name }
    #expect(matches.count == 1)
    let service = try #require(matches.first)
    let message = try #require(service["NSMessage"] as? String)
    #expect(NSStringFromSelector(selector) == message + ":userData:error:")
    #expect(service["NSPortName"] as? String == "七巧")
    #expect(service["NSSendTypes"] as? [String] == ["public.file-url"])
  }
}

@Test @MainActor func finderShelfServicesTargetSelectionOrNewShelf() {
  let id = UUID()
  let urls = [URL(fileURLWithPath: "/fixture/文件"), URL(fileURLWithPath: "/fixture/目录")]
  for service in [ShelfService.current, .new] {
    var actions: [String] = []
    let error = service.perform(
      selected: id, restoring: false, busy: false,
      read: {
        actions.append("read")
        return urls
      },
      add: { files, target in
        #expect(files == urls)
        switch (service, target) {
        case (.current, .page(let page)): #expect(page == id)
        case (.new, .new): break
        default: Issue.record("暂存架目标不匹配")
        }
        actions.append("add")
        return nil
      },
      show: { actions.append("show") })
    #expect(error == nil)
    #expect(actions == ["read", "add", "show"])
  }
}

@Test @MainActor func finderShelfServicesRejectBeforeReadingAndReturnFailuresSynchronously() {
  for service in [ShelfService.current, .new] {
    for (restoring, busy) in [(true, false), (true, true), (false, true)] {
      let error = service.perform(
        selected: UUID(), restoring: restoring, busy: busy,
        read: {
          Issue.record("暂存架不可用时不应读取文件")
          return []
        },
        add: { _, _ in
          Issue.record("不应写入")
          return nil
        }, show: { Issue.record("不应显示面板") })
      #expect(error == (restoring ? "正在恢复暂存架，请稍后重试" : ShelfIntakeError.busy.rawValue))
    }
    let protected = service.perform(
      selected: UUID(), restoring: false, busy: false,
      read: { throw ShelfIntakeError.protected },
      add: { _, _ in
        Issue.record("不应写入")
        return nil
      }, show: { Issue.record("不应显示面板") })
    #expect(protected == ShelfIntakeError.protected.rawValue)
    let failure = service.perform(
      selected: UUID(), restoring: false, busy: false,
      read: { [URL(fileURLWithPath: "/fixture/文件")] },
      add: { _, _ in "没有新增文件" }, show: { Issue.record("不应显示面板") })
    #expect(failure == "没有新增文件")
  }
}

@MainActor @Test func finderShelfServiceRejectsFullDeckBeforeInspectingBoard() throws {
  let model = Model()
  for _ in 1..<ShelfDeck.maxPages { try model.deck.create() }
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  // An empty board would report unavailable if it were inspected first.
  let before = model.deck.selected
  let reason = ShelfService.new.perform(model: model, board: board) {
    Issue.record("满架后不应显示主面板")
  }
  #expect(reason == ShelfDeck.Failure.limit.rawValue)
  #expect(model.deck.selected == before && model.deck.pages.count == ShelfDeck.maxPages)
  #expect(model.deck.pages.allSatisfy { $0.shelf.urls.isEmpty })
}

@MainActor @Test func finderShelfServiceRechecksCapacityEvenWhenSelectionReturns() throws {
  let model = Model()
  for _ in 1..<(ShelfDeck.maxPages - 1) { try model.deck.create() }
  let before = model.deck.selected
  do {
    _ = try model.withShelfDestination(.new) {
      try model.deck.create()
      try model.deck.select(before)
      return [URL]()
    }
    Issue.record("不应接受读取期间已满的目标")
  } catch ShelfDeck.Failure.limit {}
  #expect(model.deck.selected == before && model.deck.pages.count == ShelfDeck.maxPages)
  #expect(model.deck.pages.allSatisfy { $0.shelf.urls.isEmpty })
}
