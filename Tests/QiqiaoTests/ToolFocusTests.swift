import AppKit
import Testing

@testable import Qiqiao

// Real key windows compete with one another. Run explicitly on an unlocked
// desktop, serially, with synthetic content and no system clipboard writes.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["QIQIAO_TOOL_FOCUS"] == "1"))
@MainActor struct ToolFocusTests {
  @Test func pickerAcceptsFirstDigit() async throws {
    _ = NSApplication.shared
    let picker = ClipPicker()
    picker.present(Model(), target: nil)
    defer { picker.dismiss() }
    try await Task.sleep(for: .milliseconds(150))
    let panels = NSApp.windows.compactMap { $0 as? PickerPanel }.filter { $0.isVisible }
    let panel = try #require(panels.first)
    let session = try #require(panel.session)
    try #require(panel.isKeyWindow)
    func press(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
      panel.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: text,
        charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
    }
    try press("9", 25)
    try await Task.sleep(for: .milliseconds(50))
    #expect(session.query == "9")
    try press("f", 3, .command)
    #expect(session.work == nil)
    try press("f", 3, .command)
    #expect(session.work != nil)
  }

  @Test func captureToolsRecoverHiddenEditorWithoutReplacingDraft() async throws {
    _ = NSApplication.shared
    let model = Model()
    let context = try #require(CGContext(data: nil, width: 80, height: 80, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(context.makeImage())
    model.edit(image)
    let editor = try #require(model.editing)
    defer { editor.close() }
    let content = try #require(editor.contentView)
    #expect(editor.level == .floating)
    #expect(editor.collectionBehavior.contains([.moveToActiveSpace, .fullScreenAuxiliary]))
    #expect(!editor.hidesOnDeactivate)
    editor.orderOut(nil)
    model.busy = true
    #expect(model.revealEditor())
    #expect(!editor.isVisible)
    model.busy = false
    let actions: [() -> Void] = [
      { model.capture(.area) }, { model.capture(.text) }, { model.sample() },
      { model.longCapture() }, { model.importImage(clipboard: true) }, { model.edit(image) }
    ]
    for action in actions {
      editor.orderOut(nil)
      action()
      try await Task.sleep(for: .milliseconds(80))
      #expect(editor.isVisible && editor.isKeyWindow)
      #expect(model.editing === editor && editor.contentView === content)
      #expect(!model.busy && model.shotTask == nil)
    }
    editor.close()
    #expect(!model.revealEditor())
  }

  @Test func editorAcceptsKeyboardWithoutClick() async throws {
    _ = NSApplication.shared
    let model = Model()
    let context = try #require(CGContext(data: nil, width: 300, height: 180, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    model.edit(try #require(context.makeImage()), tool: .number)
    let window = try #require(model.editing)
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(300))
    try #require(window.isKeyWindow)
    for code: CGKeyCode in [21, 53] {
      let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
      key.flags = []
      let event = try #require(NSEvent(cgEvent: key))
      #expect(window.performKeyEquivalent(with: event))
    }
    #expect(model.editing == nil)
  }
}

extension ToolFocusTests {
  @Test func mainAndShortcutSwitchOneHistoryWindow() async throws {
    _ = NSApplication.shared
    let host = Qiqiao.Host()
    let model = host.model
    host.capturePasteTarget = { _ in nil }
    model.shortcut.invoke = { [weak host] action in host?.openClipboard(action) }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    host.clipPicker.makeProgress = { QueueProgress(board: board, listen: { _ in nil }) }
    let clips = ["alpha", "beta"].map {
      Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data($0.utf8)]],
        title: $0, source: "test", size: $0.utf8.count)
    }
    model.history.entries = clips
    defer { host.clipPicker.dismiss() }
    model.runFromPreferences(.pasteList)
    try await Task.sleep(for: .milliseconds(250))
    let window = try #require(NSApp.windows.compactMap { $0 as? PickerPanel }.first { $0.isVisible })
    let session = try #require(window.session)
    let height = window.frame.height
    let screen = try #require(window.screen?.visibleFrame)
    #expect(abs(window.frame.minY - screen.minY - 8) < 2)
    session.atTop = true
    #expect(abs(window.frame.maxY - screen.maxY + 8) < 2)
    session.atTop = false
    session.query = "beta"
    await session.refresh(session.request)
    try #require(session.rows.count == 1)
    model.shortcut.invoke?(.pasteStack)
    #expect(window.session === session && session.queueMode && window.frame.height > height)
    #expect(session.query == "beta" && model.queue.ids.isEmpty)
    #expect(abs(window.frame.minY - screen.minY - 8) < 2)
    session.use(0)
    #expect(model.queue.ids == [clips[1].id])
    #expect(board.string(forType: .string) == nil)
    let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
      charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    window.sendEvent(enter)
    try await Task.sleep(for: .milliseconds(120))
    #expect(session.executing && !window.isKeyWindow && !window.canBecomeKey)
    #expect(board.string(forType: .string) == "beta")
    #expect(window.frame.height == 136 && window.frame.width == 336)
    let frame = window.frame
    board.clearContents()
    board.setString("temporary", forType: .string)
    try await Task.sleep(for: .milliseconds(240))
    #expect(session.progress.pauseReason != nil && model.queue.prepared == nil)
    #expect(board.string(forType: .string) == "temporary")
    session.resumeQueue()
    #expect(window.isVisible && window.becomesKeyOnlyIfNeeded && !window.isKeyWindow)
    #expect(window.frame == frame && board.string(forType: .string) == "beta")
    #expect(model.queue.prepared == clips[1].id && model.queue.completed.isEmpty)
    let stray = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
      timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "v",
      charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9))
    window.sendEvent(stray)
    #expect(session.progress.pauseReason != nil && model.queue.completed.isEmpty)
    session.resumeQueue()
    #expect(session.progress.pauseReason == nil && model.queue.prepared == clips[1].id)
    for _ in 0..<5 {
      model.shortcut.invoke?(.pasteStack)
      #expect(!session.executing && window.frame.height > height)
      window.sendEvent(enter)
      #expect(session.executing && !window.canBecomeKey && window.frame.width == 336)
      #expect(NSApp.windows.compactMap { $0 as? PickerPanel }.filter { $0.isVisible } == [window])
    }
    #expect(abs(window.frame.maxX - screen.maxX + 12) < 2)
    model.shortcut.invoke?(.pasteStack)
    #expect(!session.executing && session.queueMode && window.frame.height > height)
    model.shortcut.invoke?(.pasteList)
    #expect(window.session === session && window.frame.height == height && !session.queueMode)
    #expect(session.query == "beta" && model.queue.ids == [clips[1].id])
    model.runFromPreferences(.pasteStack)
    model.runFromPreferences(.pasteStack)
    #expect(window.session === session && session.queueMode && model.queue.ids.count == 1)
    host.clipPicker.dismiss()
    #expect(!model.collectingCopies && !session.active && !window.isVisible)
    model.shortcut.invoke?(.pasteStack)
    try await Task.sleep(for: .milliseconds(200))
    let reopened = try #require(NSApp.windows.compactMap { $0 as? PickerPanel }.first { $0.isVisible })
    #expect(reopened.session?.queueMode == true && reopened.frame.height > height)
    #expect(model.queue.ids == [clips[1].id])
  }
}

extension ToolFocusTests {
  @Test func mouseShortcutReusesVisibleSettings() async throws {
    _ = NSApplication.shared
    let host = Qiqiao.Host()
    host.model.configure(.mouse)
    host.panel.isReleasedWhenClosed = false
    host.panel.makeKeyAndOrderFront(nil)
    defer { host.panel.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(120))
    let before = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
    try #require(before.contains(ObjectIdentifier(host.panel)))
    host.showControls(.mouse)
    try await Task.sleep(for: .milliseconds(120))
    #expect(host.panel.isVisible)
    host.showControls(.awake)
    #expect(host.model.tab == .awake && host.model.configuring && host.panel.isVisible)
    host.showControls(.mouse)
    #expect(host.model.tab == .mouse && host.model.configuring && host.panel.isVisible)
    #expect(NSApp.windows.compactMap { $0 as? Popup }.filter(\.isVisible).allSatisfy {
      before.contains(ObjectIdentifier($0))
    })
  }
}

@Test func workspaceSheetPolicyAllowsBackgroundFloatingToolsAndRevealsWorkspaceSheets() {
  // No sheet open -> every action proceeds normally
  #expect(WorkspaceSheetPolicy.decide(action: .floatingTool, appActive: false, hasSheet: false) == .proceed)
  #expect(WorkspaceSheetPolicy.decide(action: .floatingTool, appActive: true, hasSheet: false) == .proceed)
  #expect(WorkspaceSheetPolicy.decide(action: .workspacePanel, appActive: false, hasSheet: false) == .proceed)
  #expect(WorkspaceSheetPolicy.decide(action: .workspacePanel, appActive: true, hasSheet: false) == .proceed)

  // Background sheet open while user is in another app:
  // - Independent floating tools (clipboard, bar strip, search strip, status-menu shot, image editor, shelf services) MUST proceed.
  // - Workspace-targeting actions (settings, module entries, bar arrangement, workspace paste) MUST reveal the open sheet instead of silently dropping clicks.
  #expect(WorkspaceSheetPolicy.decide(action: .floatingTool, appActive: false, hasSheet: true) == .proceed)
  #expect(WorkspaceSheetPolicy.decide(action: .workspacePanel, appActive: false, hasSheet: true) == .revealExistingSheet)

  // Foreground sheet active inside Qiqiao:
  // - Floating hotkeys defer so they don't collide with active modal sheet editing.
  // - Workspace entries reveal/focus the existing sheet without switching tabs underneath it.
  #expect(WorkspaceSheetPolicy.decide(action: .floatingTool, appActive: true, hasSheet: true) == .ignoreForForegroundSheet)
  #expect(WorkspaceSheetPolicy.decide(action: .workspacePanel, appActive: true, hasSheet: true) == .revealExistingSheet)
}
