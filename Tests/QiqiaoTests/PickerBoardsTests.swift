import AppKit
import Testing

@testable import Qiqiao

@MainActor @Test func pickerBoardsRemainIndependentOfWorkspace() async throws {
  _ = NSApplication.shared
  let model = Model()
  model.settings = true
  model.query = "保持工作区"
  let a = ClipBoard(name: "常用回复", tint: .blue)
  let b = ClipBoard(name: "项目资料", tint: .mint)
  model.history.boards = [a, b, ClipBoard(name: "设计素材", tint: .purple)]
  let clips = ["会议纪要已整理，稍后发到项目群。", "下周一 10:30 进行设计评审", "https://example.org", "需求文档", "周五前完成第一轮反馈"]
    .map {
      Clip(
        parts: [[NSPasteboard.PasteboardType.string.rawValue: Data($0.utf8)]],
        title: $0, source: "示例", size: $0.utf8.count)
    }
  model.history.entries = clips
  model.history.file(clips[1], in: a.id)
  let session = PickerSession(
    model: model, target: nil,
    copy: { _, _ in
      Issue.record("unexpected write")
      return nil
    }
  ) {
    Issue.record("unexpected dismissal")
  }
  await session.refresh(session.request)
  #expect(session.rows.first?.id == clips[0].id)
  session.startBatch(all: true)
  #expect(session.batch?.count == clips.count)
  session.batch = nil
  #expect(model.dragWriters(clips[0], picker: session).count == 1)
  #expect(!session.drop(on: b.id))
  session.dragging = ClipVersion(clips[0])
  #expect(session.drop(on: b.id))
  #expect(model.history.entries[0].pinned && model.history.entries[0].boardID == b.id)
  #expect(!session.organize(clips[0], .pin(true)))
  session.scope(b.id)
  await session.refresh(session.request)
  #expect(session.rows.count == 1)
  let current = try #require(session.rows.first)
  #expect(session.organize(current, .move(nil)))
  session.scope(pinned: true)
  await session.refresh(session.request)
  #expect(session.rows.count == 2)
  let pin = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: .command,
      timestamp: 0, windowNumber: 0, context: nil, characters: "p",
      charactersIgnoringModifiers: "p",
      isARepeat: false, keyCode: 35))
  #expect(session.handle(pin))
  #expect(!model.history.entries[0].pinned)
  session.resizePreview = { _ in Issue.record("分组编辑不应改变面板尺寸") }
  let before = model.history.boards
  session.beginBoard()
  let draft = try #require(session.draft)
  for name in ["  ", a.name, String(repeating: "长", count: 33)] {
    draft.name = name
    session.saveInlineBoard(draft)
    #expect(session.draft === draft && !session.boardError.isEmpty)
    #expect(model.history.boards == before)
  }
  draft.name = "反馈"
  session.saveInlineBoard(draft)
  #expect(session.draft == nil && session.filter.boardID == draft.id)
  #expect(model.history.boards == before + [ClipBoard(id: draft.id, name: "反馈", tint: .orange)])
  session.beginBoard()
  let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
    timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
    isARepeat: false, keyCode: 53))
  #expect(session.handle(escape))
  #expect(session.draft == nil && model.history.boards.count == before.count + 1)
  session.beginBoard(item: clips[2])
  let filing = try #require(session.draft)
  filing.name = "链接"
  session.saveInlineBoard(filing)
  #expect(model.history.entries[2].boardID == filing.id)
  session.beginBoard(a)
  let rename = try #require(session.draft)
  rename.name = "回复"
  session.saveInlineBoard(rename)
  #expect(model.history.boards.first?.id == a.id && model.history.boards.first?.name == "回复")
  #expect(model.settings && model.query == "保持工作区" && model.clipEditor == nil)
  session.active = false
  #expect(model.dragWriters(clips[0], picker: session).isEmpty)
}

@MainActor @Test func pickerRailRestoresBoardButOpensHistoryAtLatestAndRejectsStaleMove() async throws {
  _ = NSApplication.shared
  let model = Model()
  let a = ClipBoard(name: "旅行", tint: .blue)
  let b = ClipBoard(name: "旅行备忘", tint: .mint)
  let clips = ["最新", "集合", "返程"].map {
    Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data($0.utf8)]],
      title: $0, source: "示例", size: $0.utf8.count)
  }
  model.history.boards = [a, b]
  model.history.entries = clips
  for item in clips.dropFirst() { model.history.file(item, in: a.id) }
  let session = PickerSession(model: model, target: nil, copy: { _, _ in
    Issue.record("归组不应写入剪贴板")
    return nil
  }) { Issue.record("归组不应关闭窗口") }
  session.scope(a.id)
  await session.refresh(session.request)
  session.select(clips[2])
  session.scope()
  await session.refresh(session.request)
  #expect(session.selected == clips[0].id)
  session.scope(a.id)
  await session.refresh(session.request)
  #expect(session.selected == clips[2].id)
  session.togglePreview()
  func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> Bool {
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
      timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
      isARepeat: false, keyCode: code))
    return session.handle(event)
  }
  #expect(try key(5, .control))
  #expect(try key(125))
  #expect(session.destination?.current(in: model.history.boards) == b)
  #expect(try key(53))
  #expect(session.destination == nil && session.preview?.id == clips[2].id)
  #expect(try key(5, .control))
  let destination = try #require(session.destination)
  destination.query = "备忘"
  #expect(destination.current(in: model.history.boards) == b)
  #expect(try key(36))
  await session.refresh(session.request)
  #expect(session.preview?.id == clips[1].id)
  #expect(session.filter.boardID == a.id && session.canUndoOrganization)
  #expect(model.history.entries[2].boardID == b.id)
  session.undoOrganization()
  await session.refresh(session.request)
  #expect(model.history.entries[2].boardID == a.id && model.history.entries[2].pinned)
  session.chooseDestination()
  model.history.entries[1].nickname = "另一窗口已编辑"
  session.fileSelected(in: b)
  #expect(model.history.entries[1].boardID == a.id)
  #expect(session.destination == nil && !session.canUndoOrganization)
}

@MainActor @Test func pickerEmptyQueryEscapeRecoversBeforeDismissal() async throws {
  _ = NSApplication.shared
  let model = Model()
  let item = Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data("ABC".utf8)]],
                  title: "ABC", source: "示例", size: 3)
  model.history.entries = [item]
  var closes = 0
  let session = PickerSession(model: model, target: nil, copy: { _, _ in
    Issue.record("unexpected write")
    return nil
  }) { closes += 1 }
  let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
    timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
    isARepeat: false, keyCode: 53))
  session.query = "zzzz-not-present"
  await session.refresh(session.request)
  #expect(session.rows.isEmpty)
  #expect(session.handle(escape))
  await session.refresh(session.request)
  #expect(session.query.isEmpty && session.searchFocus && closes == 0)
  #expect(session.rows.first?.id == item.id)
  #expect(session.handle(escape))
  #expect(closes == 1)
}

@MainActor @Test func pickerFindFocusBeforeFiltering() throws {
  _ = NSApplication.shared
  let session = PickerSession(model: Model(), target: nil) {}
  let find = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
    timestamp: 0, windowNumber: 0, context: nil, characters: "f", charactersIgnoringModifiers: "f",
    isARepeat: false, keyCode: 3))
  session.searchFocus = true
  #expect(session.handle(find))
  #expect(session.work == nil)
  #expect(session.handle(find))
  guard case .filters = session.work else { Issue.record("second find should open filters"); return }
  session.work = nil
  #expect(session.handle(find))
  #expect(session.work == nil)
}

@MainActor @Test func clipboardPanelFitsCollectionAndScreen() {
  let screen = CGSize(width: 1920, height: 1080)
  let short = Clip(parts: [["public.utf8-plain-text": Data("a".utf8)]], title: "a", source: "", size: 1)
  let image = Clip(parts: [["public.png": Data([0])]], title: "", source: "", size: 1)
  let few = Array(repeating: short, count: 4)
  let compact = ClipPicker.panelSize(few, in: screen)
  #expect(compact.width == 862)
  #expect(ClipPicker.panelSize(few + [image], in: screen).height > compact.height)
  #expect(ClipPicker.panelSize(Array(repeating: short, count: 100), in: screen).width < 1500)
  let small = ClipPicker.panelSize(few, in: CGSize(width: 800, height: 600))
  #expect(ClipPicker.readingSize(short, in: screen).height < 200)
  #expect(small.width == 784 && small.height == compact.height)
}

@MainActor @Test func pickerKeepsToolbarStillAcrossBoardChangesAndSearch() async {
  _ = NSApplication.shared
  let model = Model()
  let board = ClipBoard(name: "项目", tint: .blue)
  model.history.boards = [board]
  model.history.entries = (0..<8).map { index in
    Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data("正文".utf8)]],
         title: "正文 \(index)", source: "示例", size: 6)
  }
  model.history.file(model.history.entries[0], in: board.id)
  let session = PickerSession(model: model, target: nil) {}
  var changes = [Bool]()
  session.resizePreview = { changes.append($0) }
  await session.refresh(session.request)
  #expect(session.rows.count == 8)
  session.scope(board.id)
  await session.refresh(session.request)
  #expect(session.rows.count == 1)
  session.query = "nomatch"
  await session.refresh(session.request)
  #expect(session.rows.isEmpty)
  session.query = ""
  await session.refresh(session.request)
  #expect(changes.isEmpty)
  session.togglePreview()
  session.togglePreview()
  session.scope()
  await session.refresh(session.request)
  #expect(session.rows.count == 8)
  #expect(changes == [true, false])
}

@MainActor @Test func previewAboveHistoryTracksSelectionAndFitsSecondaryScreen() async {
  let model = Model()
  let clips = ["第一条", "另一条"].map { text in
    Clip(parts: [["public.utf8-plain-text": Data(text.utf8)]], title: text, source: "示例", size: text.utf8.count)
  }
  model.history.entries = clips
  let session = PickerSession(model: model, target: nil) { Issue.record("不应关闭历史") }
  await session.refresh(session.request)
  session.togglePreview()
  #expect(session.readingItem?.id == clips.first?.id)
  session.click(clips[1])
  #expect(session.readingItem?.id == clips[1].id && session.index == 1)
  session.togglePreview()
  #expect(session.readingItem == nil && session.index == 1)
  let screen = CGRect(x: -900, y: -200, width: 900, height: 600)
  let base = CGRect(x: -776, y: -192, width: 652, height: 214)
  let image = Clip(parts: [["public.png": Data([0])]], title: "", source: "", size: 1)
  for item in [clips[0], image] {
    let rect = ClipPicker.previewFrame(item, above: base, in: screen)
    #expect(rect.minY == base.maxY + 8 && rect.midX == base.midX)
    #expect(screen.insetBy(dx: 8, dy: 8).contains(rect))
    #expect(rect.height >= 164)
  }
}
