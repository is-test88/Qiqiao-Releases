import AppKit
import Testing
@testable import Qiqiao

@Test func quickWindowJumpRespectsFilteredResults() {
  var list = CycleList(capacity: 2)
  list.freeze(["Alpha", "Beta", "Alpine", "Alto"].enumerated().map { i, name in
    Target(pid: pid_t(i + 1), name: name, detail: "", appOnly: false)
  }, order: [1, 2, 3, 4])
  list.edit(.type("Al"))
  list.edit(.last)
  #expect(list.current?.name == "Alto")
  list.edit(.first)
  #expect(list.current?.name == "Alpha")
  list.edit(.clearQuery)
  #expect(list.query.isEmpty && list.searching && list.rows.count == 4)
}

@MainActor @Test func quickFilterAndMultiSelectionNeverWriteOnBrowse() async throws {
  let model = Model()
  let items = ["Alpha", "Beta", "Gamma"].map {
    Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data($0.utf8)]], title: $0, source: "测试", size: $0.utf8.count)
  }
  model.history.entries = items
  let session = PickerSession(model: model, target: nil, copy: { _, _ in
    Issue.record("浏览时发生了复制"); return nil
  }, close: {})
  session.query = "a"
  await session.refresh(session.request)
  let find = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
    timestamp: 0, windowNumber: 0, context: nil, characters: "f", charactersIgnoringModifiers: "f",
    isARepeat: false, keyCode: 3))
  #expect(session.handle(find))
  #expect(session.searchFocus && session.work == nil)
  #expect(session.handle(find))
  guard case .filters = session.work else { Issue.record("筛选未打开"); return }
  #expect(session.query == "a")
  session.work = nil
  session.startBatch(all: true)
  let selection = try #require(session.batch).resolve(in: model.history, visible: session.rows)
  session.pasteBatch(try selection.combined(plain: true))
  #expect(session.active)
}

@Test func quickRichTextPreservesBasicMarkupAndRefusesMismatchedFallback() async throws {
  let input = Data("<b>标题</b><br><u>内容</u><script>ignored</script>".utf8)
  let data = try await PickerRichText.sanitize(input, html: true, plain: Data("标题\n内容".utf8))
  let result = try #require(NSAttributedString(rtf: data, documentAttributes: nil))
  #expect(result.string == "标题\n内容")
  let font = try #require(result.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
  #expect(font.fontDescriptor.symbolicTraits.contains(.bold))
  #expect(result.attribute(.underlineStyle, at: 3, effectiveRange: nil) != nil)
  await #expect(throws: (any Error).self) {
    _ = try await PickerRichText.sanitize(input, html: true, plain: Data("不同".utf8))
  }
}

@MainActor @Test func quickExtensionAddsTimeAndRejectsOverflow() throws {
  let power = Power()
  defer { power.stop() }
  #expect(!power.extend(minutes: 15))
  let end = Date.now.addingTimeInterval(600)
  try #require(power.startUntil(end, display: false))
  try #require(power.extend(minutes: 15))
  #expect(power.end == end.addingTimeInterval(900))
  let id = power.sessionID
  #expect(!power.extend(minutes: 1440 + 1))
  #expect(power.sessionID == id)
  let tomorrow = Date.now.addingTimeInterval(24.9 * 3600)
  try #require(power.startUntil(tomorrow, display: false))
  #expect(!power.extend(minutes: 15))
  #expect(power.end == tomorrow)
}

@MainActor @Test func quickDrawingKeyDoesNotCommitOrRepeat() throws {
  _ = NSApplication.shared
  let view = RegionView(frame: CGRect(x: 0, y: 0, width: 970, height: 620))
  view.editingEnabled = true
  view.action = { _, _ in Issue.record("切换工具时不应输出") }
  view.rect = CGRect(x: 60, y: 180, width: 730, height: 300)
  let toolbar = try #require(view.subviews.compactMap { $0 as? NSStackView }.first)
  let arrow = try #require(toolbar.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.tag == RegionAction.arrow.rawValue })
  for repeating in [false, true] {
    view.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: 0, windowNumber: 0, context: nil, characters: "4", charactersIgnoringModifiers: "4",
      isARepeat: repeating, keyCode: 21)))
    #expect(arrow.layer?.backgroundColor != nil)
  }
}
