import AppKit
import Testing

@testable import Qiqiao

private func applications() -> [Target] {
  (1...9).map { Target(pid: pid_t($0), name: "App \($0)", detail: "打开应用", appOnly: true) }
}

@Test func tabSearchReachesDuplicateTitlesBeyondTheCollapsedList() {
  let tabs = (1...(WindowResults.summaryLimit + 2)).map { index in
    WindowTab(id: UUID(), group: 1, index: index, title: index == 1 ? "其他" : "文稿", selected: false)
  }
  let original = WindowResults.visible(tabs, expanded: false)
  #expect(original.last?.id != tabs.last?.id)
  let matches = tabs.filter { $0.matches("文稿") }
  let search = WindowResults.visible(matches, expanded: false, query: "文稿")
  #expect(search.map(\.id) == tabs.dropFirst().map(\.id))
  #expect(WindowResults.visible(tabs, expanded: true).map(\.id) == tabs.map(\.id))
}

@Test func windowStateRemainsDistinctFromApplicationState() {
  let window = Target(pid: 77, name: "文稿", detail: "第一节", appOnly: false, hidden: true, fullScreen: true)
  let app = Target(pid: 77, name: "文稿", detail: "", appOnly: true, hidden: true, fullScreen: true)
  #expect(window.windowMarkers == [.hidden, .fullScreen])
  #expect(app.windowMarkers == [.hidden])
}

@Test func searchKeepsPendingReverseAndHoverPage() {
  let apps = applications()
  var list = CycleList()
  list.move(-1)
  list.edit(.search)
  list.freeze(apps, order: [])
  #expect(list.current?.id == apps.last?.id)
  #expect(list.current?.appOnly == true)

  list.move(-4)
  list.anchor(.zero)
  let page = list.visible.map(\.id)
  list.hover(page.last!, at: CGPoint(x: 10, y: 10))
  list.edit(.search)
  #expect(list.visible.map(\.id) == page)
  #expect(list.current?.id == page.last)
}

@Test func searchKeepsIdentityAcrossFilteringAndNeverSelectsHiddenRows() {
  let apps = applications()
  var list = CycleList()
  list.freeze(apps, order: [])
  list.move(5)
  list.edit(.type("App"))
  #expect(list.current?.id == apps[5].id)
  list.edit(.type(" 2"))
  #expect(list.current?.id == apps[1].id)
  list.edit(.erase)
  #expect(list.current?.id == apps[1].id)
  list.edit(.type("x"))
  list.edit(.move(-1))
  #expect(list.current == nil && list.visible.isEmpty && list.cursor == 0)
  list.edit(.erase)
  #expect(list.current?.id == apps.first?.id)
}

@Test func pointerPressDefersReleaseUntilSearchButtonActs() {
  var list = CycleList()
  list.freeze(applications(), order: [])
  var release = CycleRelease()
  let now = ContinuousClock.now
  #expect(release.decision(at: now, held: false, list: list, pointerDown: true) == .wait)
  list.edit(.search)
  #expect(release.decision(at: now + .seconds(1), held: false, list: list) == .wait)
}

@Test @MainActor func keyboardMovementUnderStationaryPointerAndEscape() throws {
  func key(_ code: UInt16, _ text: String, searching: Bool = false) throws -> CycleAction {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0,
        windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
        isARepeat: false, keyCode: code))
    return CycleAction.read(event, searching: searching)
  }
  let apps = applications()
  var list = CycleList()
  list.freeze(apps, order: [])
  let point = CGPoint(x: 60, y: 60)
  list.anchor(point)
  for (code, text) in [(38, "j"), (37, "l"), (124, ""), (125, "")] {
    list.edit(try key(UInt16(code), text))
    list.hover(list.visible.first!.id, at: point)
  }
  #expect(list.current?.id == apps[4].id)
  for (code, text) in [(4, "h"), (40, "k"), (123, ""), (126, "")] {
    list.edit(try key(UInt16(code), text))
  }
  #expect(list.current?.id == apps[0].id)
  list.edit(.search)
  for text in ["h", "j", "k", "l"] {
    #expect(try key(38, text, searching: list.searching) == .type(text))
  }
  #expect(try key(53, "", searching: list.searching) == .cancel)
}
