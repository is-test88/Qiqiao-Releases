import SwiftUI
import Testing
@testable import Qiqiao

private struct WorkspaceCards: View {
  let model: Model
  var body: some View {
    HStack(spacing: 12) {
      ForEach(model.history.entries) { item in
        ClipCard(model: model, item: item, active: false, select: {}, use: {}, preview: {}, pin: {})
      }
    }
  }
}

@MainActor private func cardPanel(_ content: some View, height: CGFloat) -> NSPanel {
  let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 652, height: height),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  panel.isReleasedWhenClosed = false
  panel.appearance = NSAppearance(named: .aqua)
  let host = NSHostingView(rootView: content)
  host.sizingOptions = []
  panel.contentView = host
  return panel
}

private struct CardBands: Equatable {
  let width: Int
  let height: Int
  let title: Data
  let content: Data

  // Compare the entire row below the title, including all card borders and
  // spaces between cards. Any shift in a glyph, line, or neighbor must fail.
  @MainActor init(_ panel: NSPanel, title: Range<Int>, content: Range<Int>) throws {
    let host = try #require(panel.contentView)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let pixels = try #require(bitmap.bitmapData)
    width = bitmap.pixelsWide
    height = bitmap.pixelsHigh
    let scale = Double(bitmap.pixelsHigh) / host.bounds.height
    func band(_ range: Range<Int>) throws -> Data {
      let start = Int(Double(range.lowerBound) * scale)
      let end = Int(Double(range.upperBound) * scale)
      try #require(start >= 0 && end <= bitmap.pixelsHigh && end > start)
      var data = Data()
      for y in start..<end {
        data.append(pixels.advanced(by: y * bitmap.bytesPerRow), count: bitmap.pixelsWide * bitmap.bitsPerPixel / 8)
      }
      return data
    }
    self.title = try band(title)
    self.content = try band(content)
  }

  func sameBody(as before: Self) -> Bool {
    width == before.width && height == before.height && content == before.content
  }
}

@MainActor @Test(arguments: [178, 214])
func clipCardRenameRendersStableTextAndNeighbors(height: Int) async throws {
  _ = NSApplication.shared
  let suite = "qiqiao.test.card-layout.\(UUID())"
  let defaults = try #require(UserDefaults(suiteName: suite))
  let clipboard = NSPasteboard.withUniqueName()
  defer { defaults.removePersistentDomain(forName: suite); clipboard.releaseGlobally() }
  let model = Model(clipDefaults: defaults, menuDefaults: defaults)
  let samples = ["短文本", "请核对资料出处和本次验收结论，避免遗漏。", "第一行是标题\n第二行是说明\n第三行是日期"]
  model.history.entries = samples.map { text in
    Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)]], title: text,
         source: "项目文档", size: text.utf8.count)
  }
  let session = PickerSession(model: model, target: nil, copy: { _, _ in
    Issue.record("Renaming must not copy"); return nil
  }, progress: QueueProgress(board: clipboard, listen: { _ in nil }), close: {})
  await session.refresh(session.request)
  let picker = cardPanel(PickerList(session: session), height: CGFloat(height))
  let workspace = cardPanel(WorkspaceCards(model: model), height: 260)
  defer { picker.close(); workspace.close() }

  func render() async throws -> (picker: CardBands, workspace: CardBands) {
    try await Task.sleep(for: .milliseconds(60))
    return (try CardBands(picker, title: 20..<50, content: 60..<(height - 61)),
            try CardBands(workspace, title: 38..<73, content: 82..<218))
  }

  let originalIDs = model.history.entries.map(\.id)
  for index in samples.indices {
    let item = model.history.entries[index]
    session.select(item)
    let before = try await render()
    // Reject an unavailable or empty renderer instead of accepting two blank images.
    try #require(Set(before.picker.content).count > 16 && Set(before.workspace.content).count > 16)
    session.beginWork("r", item: item)
    let draft = try #require(session.renaming)
    for name in ["", "小结", String(repeating: "资料", count: 40)] {
      draft.text = name
      let editing = try await render()
      #expect(editing.picker.title != before.picker.title)
      #expect(editing.picker.sameBody(as: before.picker))
      #expect(editing.workspace == before.workspace)
    }
    draft.error = "名称最多 80 个字符"
    let error = try await render()
    #expect(error.picker.sameBody(as: before.picker))
    try #require(session.saveEntry(draft.text, renaming: item))
    #expect(session.rows.map(\.id) == originalIDs)
    #expect(model.history.entries[index].nickname == draft.text)
    let saved = try await render()
    #expect(saved.picker.title != before.picker.title && saved.workspace.title != before.workspace.title)
    #expect(saved.picker.sameBody(as: before.picker) && saved.workspace.sameBody(as: before.workspace))
    session.beginWork("r", item: model.history.entries[index])
    let cancel = try #require(session.renaming)
    cancel.text = "不保留这个名称"
    _ = try await render()
    session.work = nil
    let back = try await render()
    #expect(back.picker == saved.picker && back.workspace == saved.workspace)
    #expect(model.history.entries[index].nickname == draft.text)
    session.undoOrganization()
    let undo = try await render()
    #expect(undo.picker == before.picker && undo.workspace == before.workspace)
    #expect(model.history.entries[index].nickname == nil)
  }

  var compact = model.history.entries[0]
  let screen = CGSize(width: 1440, height: 900)
  let initial = ClipPicker.panelSize([compact], in: screen)
  compact.nickname = String(repeating: "字", count: 80)
  #expect(ClipPicker.panelSize([compact], in: screen) == initial)
}

@MainActor @Test func clipCardRenameRefiltersNamesAndKeepsConcurrentFiling() async throws {
  let suite = "qiqiao.test.card-filter.\(UUID())"
  let defaults = try #require(UserDefaults(suiteName: suite))
  let clipboard = NSPasteboard.withUniqueName()
  defer { defaults.removePersistentDomain(forName: suite); clipboard.releaseGlobally() }
  let model = Model(clipDefaults: defaults, menuDefaults: defaults)
  var clip = Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data("content".utf8)]],
                  title: "content", source: "sample", size: 7)
  clip.nickname = "origin"
  model.history.entries = [clip]
  let session = PickerSession(model: model, target: nil, copy: { _, _ in
    Issue.record("Renaming must not copy"); return nil
  }, progress: QueueProgress(board: clipboard, listen: { _ in nil }), close: {})
  session.query = "origin"
  await session.refresh(session.request)
  try #require(session.rows.count == 1)
  session.beginWork("r", item: clip)
  model.history.entries[0].pinned = true
  await session.refresh(session.request)
  try #require(session.saveEntry("updated", renaming: clip))
  #expect(session.rows.isEmpty)
  await session.refresh(session.request)
  #expect(session.query == "origin" && session.rows.isEmpty)
  #expect(session.displayPage(for: session.request)?.offsets.isEmpty == true)
  session.undoOrganization()
  await session.refresh(session.request)
  #expect(session.rows.first?.nickname == "origin")
  #expect(session.rows.first?.pinned == true)
}

@MainActor @Test func clipCardRenameKeepsScrolledSearchAliveUntilTheIndexCatchesUp() async throws {
  _ = NSApplication.shared
  let suite = "qiqiao.test.scrolled-rename.\(UUID())"
  let defaults = try #require(UserDefaults(suiteName: suite))
  let board = NSPasteboard.withUniqueName()
  defer { defaults.removePersistentDomain(forName: suite); board.releaseGlobally() }
  let model = Model(clipDefaults: defaults, menuDefaults: defaults)
  model.history.entries = (0..<20).map { i in
    let text = "\(i + 1) · 项目资料核对进度，记录相邻卡片文字。\n第 3 行"
    return Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)]],
                title: text, source: "隔离样本", size: text.utf8.count)
  }
  let session = PickerSession(model: model, target: nil, copy: { _, _ in
    Issue.record("Unverified search results cannot be copied"); return nil
  }, progress: QueueProgress(board: board, listen: { _ in nil }), close: {})
  session.query = "项目资料"
  await session.refresh(session.request)
  try #require(session.rows.count == 20)
  let picker = cardPanel(PickerList(session: session), height: 214)
  defer { picker.close() }
  let host = try #require(picker.contentView)
  func rail(_ view: NSView) -> NSScrollView? {
    if let scroll = view as? NSScrollView, let doc = scroll.documentView, doc.frame.width > 2000 {
      return scroll
    }
    for child in view.subviews {
      if let scroll = rail(child) { return scroll }
    }
    return nil
  }
  let item = model.history.entries[9]
  session.select(item)
  // Let ScrollViewReader reveal the selected item before manually scrolling.
  // Otherwise its initial reveal can race the test when AppKit is busy.
  let deadline = ContinuousClock.now + .seconds(5)
  repeat {
    try await Task.sleep(for: .milliseconds(30))
    host.layoutSubtreeIfNeeded()
  } while (rail(host)?.contentView.bounds.minX ?? 0) < 1000 && ContinuousClock.now < deadline
  let initial = try #require(rail(host))
  initial.contentView.scroll(to: CGPoint(x: 1763, y: 0))
  initial.reflectScrolledClipView(initial.contentView)
  try await Task.sleep(for: .milliseconds(100))
  let before = try CardBands(picker, title: 20..<50, content: 60..<153)
  let origin = initial.contentView.bounds.origin
  try #require(origin.x == 1763 && Set(before.content).count > 16)
  func expectStable() throws {
    let current = try CardBands(picker, title: 20..<50, content: 60..<153)
    #expect(rail(host) === initial)
    #expect(initial.contentView.bounds.origin == origin)
    #expect(current.sameBody(as: before))
  }

  session.beginWork("r", item: item)
  session.renaming?.text = "新卡片名称"
  try await Task.sleep(for: .milliseconds(60))
  try expectStable()
  session.work = nil
  try await Task.sleep(for: .milliseconds(60))
  try expectStable()
  session.beginWork("r", item: item)
  try await Task.sleep(for: .milliseconds(60))
  try #require(session.saveEntry("新卡片名称", renaming: item))
  // The gap is synchronous by design. Rendering must keep the viewport without
  // handing off a result that may have matched only the previous nickname.
  try expectStable()
  session.use(9)
  await session.refresh(session.request)
  try await Task.sleep(for: .milliseconds(60))
  try expectStable()
  try #require(session.rows.count == 20)
  #expect(session.rows[9].nickname == "新卡片名称" && session.index == 9)
  session.undoOrganization()
  try expectStable()
  await session.refresh(session.request)
  try await Task.sleep(for: .milliseconds(60))
  try expectStable()
  try #require(session.rows.count == 20)
  #expect(session.rows[9].nickname == nil && session.selected == item.id)
}
