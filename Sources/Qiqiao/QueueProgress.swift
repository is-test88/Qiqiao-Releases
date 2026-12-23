import AppKit
import Carbon

// The destination receives the original keystroke. Never synthesize a paste.
@MainActor @Observable final class QueueProgress {
  typealias Monitor = @MainActor (@escaping @MainActor () -> Void) -> (() -> Void)?
  private let board: NSPasteboard
  private let listen: Monitor
  private let focus: @MainActor () -> (() -> Bool)?
  private(set) var active = false
  private(set) var pauseReason: String?

  func pause(_ reason: String = "已暂停") {
    stop()
    pauseReason = reason
  }

  private func interrupted(_ model: Model, _ reason: String) {
    pause(reason)
    version = board.changeCount
    model.queue.invalidate()
  }
  @ObservationIgnored private var removeMonitor: (() -> Void)?
  @ObservationIgnored private var pending: Task<Void, Never>?
  @ObservationIgnored private var revision: UUID?
  @ObservationIgnored private var version = -1

  init(board: NSPasteboard = .general, listen: @escaping Monitor = QueueProgress.listenForPaste,
       focus: @escaping @MainActor () -> (() -> Bool)? = QueueProgress.pasteRecipient) {
    self.board = board
    self.listen = listen
    self.focus = focus
  }

  // A user-issued paste is already routed by macOS. Custom editors often expose
  // only their app/window. Never use this check to post keys or activate an app.
  private static func pasteRecipient() -> (() -> Bool)? {
    #if QIQIAO_STORE
    // Store builds advance manually. Do not link the focused-field reader
    // through this default closure when the global monitor is unavailable.
    return nil
    #else
    guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
      app.isActive, PasteTarget.sessionActive, !IsSecureEventInputEnabled() else { return nil }
    return {
      guard PasteTarget.sessionActive, !IsSecureEventInputEnabled(), !app.isTerminated,
        app.isActive, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
      else { return false }
      let root = AXUIElementCreateApplication(app.processIdentifier)
      AXUIElementSetMessagingTimeout(root, 0.025)
      var raw: CFTypeRef?
      if AXUIElementCopyAttributeValue(root, kAXFocusedUIElementAttribute as CFString, &raw) == .success,
        let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() {
        let field = raw as! AXUIElement
        AXUIElementSetMessagingTimeout(field, 0.025)
        var role: CFTypeRef?
        if AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &role) == .success,
          role as? String == kAXSecureTextFieldSubrole { return false }
      }
      return app.isActive && !IsSecureEventInputEnabled()
    }
    #endif
  }

  private static func listenForPaste(_ received: @escaping @MainActor () -> Void) -> (() -> Void)? {
    guard !AppEnvironment.sandboxed, AXIsProcessTrusted(),
      let monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { event in
        guard !event.isARepeat, event.keyCode == kVK_ANSI_V,
          event.modifierFlags.intersection([.control, .option, .shift, .command]) == .command
        else { return }
        MainActor.assumeIsolated { received() }
      }) else { return nil }
    return { NSEvent.removeMonitor(monitor) }
  }

  func stop() {
    pending?.cancel()
    pending = nil
    removeMonitor?()
    removeMonitor = nil
    active = false
    revision = nil
  }

  private var format: PasteFormat = .automatic

  func start(_ model: Model, format: PasteFormat = .automatic) {
    self.format = format
    resume(model)
  }

  func resume(_ model: Model) {
    stop()
    guard PasteTarget.sessionActive, !model.queue.ids.isEmpty,
      !model.historyStorage.restoring, !model.clipMigration.busy else { return }
    model.collectingCopies = false
    removeMonitor = listen { [weak self, weak model] in
      guard let self, let model, self.active else { return }
      self.observed(model)
    }
    active = removeMonitor != nil
    prepare(model)
  }

  func advanceManually(_ model: Model) {
    stop()
    model.collectingCopies = false
    guard !model.queue.ids.isEmpty else { model.say("请先选择要粘贴的记录"); return }
    if model.queue.prepared != nil {
      guard model.queue.confirm(current: board.changeCount) else {
        interrupted(model, "剪贴板已更改 · 已暂停")
        return
      }
      if model.queue.ids.isEmpty { model.say("已全部完成"); return }
    }
    prepare(model)
  }

  private func prepare(_ model: Model) {
    guard let id = model.queue.ids.first,
      let item = model.history.entries.first(where: { $0.id == id }), !item.expired(at: Date()),
      !model.historyStorage.restoring, !model.clipMigration.busy, PasteTarget.sessionActive,
      let change = model.writeForPaste(item, format: format, to: board, promote: false)
    else { interrupted(model, "无法复制 · 已暂停"); return }
    pauseReason = nil
    model.queue.prepare(id, change: change)
    version = change
    revision = model.queue.revision
    model.say(active ? "请在目标应用按 ⌘V，每次粘贴一条" : "已复制，请在粘贴后确认")
  }

  private func observed(_ model: Model) {
    guard pending == nil else {
      interrupted(model, "操作过快 · 已暂停")
      return
    }
    guard revision == model.queue.revision, model.queue.prepared != nil, version == board.changeCount
    else { interrupted(model, "剪贴板已更改 · 已暂停"); return }
    guard let sameRecipient = focus()
    else { interrupted(model, "请先选中输入框 · 已暂停"); return }
    pending = Task { [weak self, weak model] in
      do { try await Task.sleep(for: .milliseconds(85)) } catch { return }
      guard let self, let model, self.active else { return }
      self.pending = nil
      guard sameRecipient(), self.revision == model.queue.revision,
        self.version == self.board.changeCount,
        model.queue.confirm(current: self.version)
      else { self.interrupted(model, self.version == self.board.changeCount ? "目标已切换 · 已暂停" : "剪贴板已更改 · 已暂停"); return }
      if model.queue.ids.isEmpty {
        self.stop()
        model.say("已全部完成")
      } else { self.prepare(model) }
    }
  }

  func reconcile(_ model: Model) {
    guard !model.queue.ids.isEmpty else { stop(); return }
    if version != board.changeCount {
      interrupted(model, "剪贴板已更改 · 已暂停")
    } else if pauseReason == nil && (model.queue.prepared == nil || model.queue.revision != revision || model.collectingCopies) {
      interrupted(model, "队列已更改 · 已暂停")
    }
  }
}
