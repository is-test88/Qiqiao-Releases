import AppKit
import Carbon

struct PasteCheck {
  let pid: pid_t
  let change: Int
  let deadline = ContinuousClock.now.advanced(by: .milliseconds(500))
  func canActivate(front: pid_t?, current: Int, active: Bool, cancelled: Bool) -> Bool {
    pid > 0 && pid != getpid() && (front == getpid() || front == pid)
      && change == current && active && !cancelled
  }
  func allowed(front: pid_t?, current: Int, focused: Bool, modifiers: NSEvent.ModifierFlags) -> Bool
  {
    pid > 0 && front == pid && change == current && focused
      && modifiersReleased(modifiers)
  }
  func modifiersReleased(_ modifiers: NSEvent.ModifierFlags) -> Bool {
    modifiers.intersection([.command, .control, .option, .shift, .function]).isEmpty
  }
}

// An application alias can be stable across different documents. Equality
// between successive snapshots is useful only after checking ownership.
struct PasteFocus<Handle: Equatable>: Equatable {
  let window: Handle
  let field: Handle

  init?(pid: pid_t, root: Handle, window: Handle, field: Handle, owner: Handle?,
        windowPID: pid_t, fieldPID: pid_t, windowRole: String?, fieldRole: String?) {
    guard pid > 0, windowPID == pid, fieldPID == pid, root != window, root != field,
      window != field, owner == window, windowRole == kAXWindowRole,
      let fieldRole, !fieldRole.isEmpty, fieldRole != kAXApplicationRole, fieldRole != kAXWindowRole
    else { return nil }
    self.window = window
    self.field = field
  }
}

@MainActor final class PasteTarget {
  private typealias Focus = PasteFocus<AXUIElement>
  private let app: NSRunningApplication
  private let focus: Focus
  static var sessionActive: Bool {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return session[kCGSessionOnConsoleKey] as? Bool == true
      && session[kCGSessionLoginDoneKey] as? Bool == true
  }
  private static func focused(_ pid: pid_t) -> Focus? {
    guard !AppEnvironment.sandboxed, AXIsProcessTrusted(), !IsSecureEventInputEnabled()
    else { return nil }
    let root = AXUIElementCreateApplication(pid)
    let deadline = ContinuousClock.now + .milliseconds(100)
    func read(_ element: AXUIElement, _ keys: [String]) -> [AnyObject]? {
      var result: CFArray?
      let remaining = ContinuousClock.now.duration(to: deadline)
      guard remaining > .zero, !Task.isCancelled,
        AXUIElementSetMessagingTimeout(element, Float(remaining / .seconds(1))) == .success,
        AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &result) == .success,
        let values = result as? [AnyObject], values.count == keys.count, ContinuousClock.now <= deadline
      else { return nil }
      return values
    }
    func element(_ value: AnyObject) -> AXUIElement? {
      guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
      return (value as! AXUIElement)
    }
    var windowPID: pid_t = 0
    var fieldPID: pid_t = 0
    let keys = [kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute]
    guard let pair = read(root, keys),
      let window = element(pair[0]), let field = element(pair[1]),
      AXUIElementGetPid(window, &windowPID) == .success, windowPID == pid,
      AXUIElementGetPid(field, &fieldPID) == .success, fieldPID == pid,
      let roles = read(window, [kAXRoleAttribute]),
      let attributes = read(field, [kAXRoleAttribute, kAXWindowAttribute, kAXSubroleAttribute]),
      permitsSubrole(attributes[2]),
      let latest = read(root, keys), element(latest[0]) == window, element(latest[1]) == field
    else { return nil }
    return Focus(pid: pid, root: root, window: window, field: field, owner: element(attributes[1]),
      windowPID: windowPID, fieldPID: fieldPID, windowRole: roles[0] as? String,
      fieldRole: attributes[0] as? String)
  }

  static func permitsSubrole(_ value: AnyObject) -> Bool {
    if let role = value as? String { return role != kAXSecureTextFieldSubrole }
    guard CFGetTypeID(value) == AXValueGetTypeID() else { return false }
    var error = AXError.failure
    guard AXValueGetValue(value as! AXValue, .axError, &error) else { return false }
    return error == .attributeUnsupported || error == .noValue
  }
  init?() {
    guard !AppEnvironment.sandboxed, Self.sessionActive,
      let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
      let focus = Self.focused(app.processIdentifier), app.isActive
    else { return nil }
    self.app = app
    self.focus = focus
  }
  var name: String { app.localizedName ?? "原应用" }
  func send(_ check: PasteCheck) async -> Bool {
    func ready() -> Bool {
      !app.isTerminated && check.pid == pid && !IsSecureEventInputEnabled()
        && check.canActivate(
          front: NSWorkspace.shared.frontmostApplication?.processIdentifier,
          current: NSPasteboard.general.changeCount, active: Self.sessionActive,
          cancelled: Task.isCancelled)
        && ContinuousClock.now < check.deadline
    }
    guard !Task.isCancelled, CGPreflightPostEventAccess(), ready(), app.activate() else {
      return false
    }
    var returned = false
    for _ in 0..<12 {
      do { try await Task.sleep(for: .milliseconds(35)) } catch { return false }
      guard ready() else { return false }
      // Only wait for activation and modifier release. A changed focus ends this request.
      if !app.isActive {
        if returned { return false }
        continue
      }
      returned = true
      guard let field = Self.focused(pid), focus == field else { return false }
      guard ready(), app.isActive else { return false }
      if !check.modifiersReleased(NSEvent.modifierFlags) { continue }
      guard
        let down = CGEvent(
          keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
        let up = CGEvent(
          keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
      else { return false }
      down.flags = .maskCommand
      up.flags = .maskCommand
      guard CGPreflightPostEventAccess(), AXIsProcessTrusted(), ready(), app.isActive,
        check.allowed(
          front: NSWorkspace.shared.frontmostApplication?.processIdentifier,
          current: NSPasteboard.general.changeCount, focused: focus == field,
          modifiers: NSEvent.modifierFlags)
      else { return false }
      down.postToPid(pid)
      up.postToPid(pid)
      return true
    }
    return false
  }
  var stillFocused: Bool {
    Self.sessionActive && app.isActive && Self.focused(pid) == focus
  }
  var pid: pid_t { app.processIdentifier }
}

extension Model {
  func cancelPendingPaste() {
    pasteTask?.cancel()
    pasteTask = nil
    pasteTarget = nil
    queue.invalidate()
  }
  func pasteToPrevious(_ item: Clip, format: PasteFormat = .automatic) {
    guard let version = copyForPaste(item, format: format) else { return }
    guard let target = pasteTarget else {
      say("无法确认目标，仅复制。请在原应用按 ⌘V")
      return
    }
    hide()
    sendCopiedVersion(version, to: target)
  }

  func sendCopiedVersion(_ version: Int, to target: PasteTarget) {
    let check = PasteCheck(pid: target.pid, change: version)
    pasteTask = Task { [weak self] in
      let sent = await target.send(check)
      if !sent && !Task.isCancelled {
        self?.say("目标、权限或剪贴板有变化，未发送粘贴")
      }
    }
  }
}
