import AppKit
import Carbon
import Observation

@MainActor protocol MouseButtonInput: AnyObject {
  func start(
    perform: @escaping @MainActor (Int) -> Bool, interrupted: @escaping @MainActor () -> Void
  ) -> Bool
  func stop()
}

extension MouseButtonDriver: MouseButtonInput {}

@MainActor @Observable final class MouseButtons {
  struct Target: Equatable {
    let pid: pid_t
    let id: String
    @MainActor static func current() -> Self? {
      guard let app = NSWorkspace.shared.frontmostApplication, app.isActive,
        app.activationPolicy == .regular, !app.isTerminated, let id = app.bundleIdentifier
      else { return nil }
      return Self(pid: app.processIdentifier, id: id)
    }
  }

  struct Environment {
    var target: @MainActor () -> Target? = Target.current
    var permitted: @MainActor () -> Bool = { AXIsProcessTrusted() && CGPreflightPostEventAccess() }
    var available: @MainActor () -> Bool = {
      PasteTarget.sessionActive && !IsSecureEventInputEnabled()
    }
    var hasConflict: @MainActor () -> Bool = {
      InputConflict.mouse.isRunning
    }
    var open: @MainActor (MouseOpenAccess, MouseOpenTarget.Kind) async throws -> Void = {
      access, kind in
      defer { withExtendedLifetime(access) {} }
      let workspace = NSWorkspace.shared
      let configuration = NSWorkspace.OpenConfiguration()
      configuration.activates = true
      configuration.createsNewApplicationInstance = false
      try Task.checkCancellation()
      if kind == .application {
        _ = try await workspace.openApplication(at: access.url, configuration: configuration)
      } else {
        _ = try await workspace.open(access.url, configuration: configuration)
      }
    }
    var send: @MainActor (pid_t, CGEvent, CGEvent) -> Void = { pid, down, up in
      down.postToPid(pid)
      up.postToPid(pid)
    }
  }

  private let input: any MouseButtonInput
  private let environment: Environment
  private var store: UserDefaults?
  private(set) var rules = MouseButtonRules()
  private(set) var enabled = false
  private(set) var damaged = false
  private(set) var message = ""
  var editing = false {
    didSet {
      if oldValue != editing { invalidate() }
    }
  }
  private var choice: Task<Void, Never>?
  private var opening: Task<Void, Never>?
  private var generation = UUID()
  var choosing: Bool { choice != nil }
  func waitForOpen() async { await opening?.value }
  func waitForChoice() async { await choice?.value }

  func foregroundChanged() {
    opening?.cancel()
  }

  private func invalidate() {
    generation = UUID()
    choice?.cancel()
    choice = nil
    opening?.cancel()
    opening = nil
  }

  @concurrent private static func capture(_ url: URL, kind: MouseOpenTarget.Kind) async throws
    -> MouseOpenTarget
  {
    try Task.checkCancellation()
    return try MouseOpenTarget.capture(url, kind: kind)
  }

  @concurrent private static func resolve(_ target: MouseOpenTarget) async throws -> MouseOpenAccess
  {
    try Task.checkCancellation()
    return try target.resolve()
  }

  func choose(_ url: URL, kind: MouseOpenTarget.Kind, button: Int, app: String?) {
    guard editing, !choosing, !damaged else { return }
    let token = generation
    choice = Task { [weak self] in
      defer { if self?.generation == token { self?.choice = nil } }
      do {
        let target = try await Self.capture(url, kind: kind)
        try Task.checkCancellation()
        guard let self, self.generation == token, self.editing else { return }
        self.set(.open(target), button: button, app: app)
      } catch {
        if !Task.isCancelled, self?.generation == token {
          self?.message = "无法保存，请选择本机应用、普通文档或文件夹"
        }
      }
    }
  }

  private func schedule(_ target: MouseOpenTarget, app: Target, button: Int) -> Bool {
    // No file system work on the tap callback. A held button must not launch twice.
    guard opening == nil else { return true }
    let token = generation
    opening = Task { [weak self] in
      defer { if self?.generation == token { self?.opening = nil } }
      do {
        let access = try await Self.resolve(target)
        try Task.checkCancellation()
        guard let self, self.generation == token, self.enabled, !self.editing,
          self.rules.resolved(button, app: app.id) == .open(target),
          self.environment.permitted(), !self.environment.hasConflict(), self.environment.available(),
          self.environment.target() == app
        else { return }
        do {
          try await self.environment.open(access, target.kind)
          if !Task.isCancelled { self.message = "已交给系统打开" }
        } catch {
          if !Task.isCancelled { self.message = "无法打开，请检查默认应用或重新选择目标" }
        }
      } catch {
        if !Task.isCancelled, self?.generation == token {
          self?.message = "目标或授权已变化，请重新选择要打开的项目"
        }
      }
    }
    return true
  }
  var conflict: @MainActor (MouseShortcut) -> Bool = { _ in false }

  init(input: any MouseButtonInput = MouseButtonDriver(), environment: Environment = .init()) {
    self.input = input
    self.environment = environment
  }

  func load(_ defaults: UserDefaults) {
    stop()
    store = defaults
    do {
      rules = try MouseButtonStore.load(defaults)
      damaged = false
      message = ""
    } catch {
      rules = MouseButtonRules()
      damaged = true
      message = error.localizedDescription
    }
  }

  #if !QIQIAO_STORE
  let tools = MouseTools()
  #endif
  private var hasAction: Bool {
    #if !QIQIAO_STORE
    if tools.script != nil { return true }
    #endif
    return ([nil] + rules.apps.map(Optional.some)).contains { app in
      rules.buttons(app: app).contains { button in
        if let binding = rules.binding(button, app: app) { return binding != .system }
        return false
      }
    }
  }

  func set(_ binding: MouseBinding?, button: Int, app: String?) {
    guard !damaged else { return }
    if case .shortcut(let key) = binding, conflict(key) {
      message = "与七巧快捷键冲突，请更换组合键"
      return
    }
    do {
      var next = rules
      try next.set(binding, button: button, app: app)
      if let store { try MouseButtonStore.save(next, to: store) }
      invalidate()
      rules = next
      if enabled && !hasAction { stop() }
      message = enabled ? "已保存，退出编辑后生效" : "已保存，开启按键映射后生效"
    } catch { message = error.localizedDescription }
  }

  func reset() {
    stop()
    do {
      if let store { try MouseButtonStore.clear(store) }
      rules = MouseButtonRules()
      damaged = false
      message = "已清除按键映射"
    } catch { message = error.localizedDescription }
  }

  func start() {
    guard !enabled, !damaged else { return }
    guard hasAction else {
      message = "请先为中键或侧键选择操作"
      return
    }
    guard !environment.hasConflict() else {
      message = "请先退出其他鼠标增强工具，避免按键冲突"
      return
    }
    guard environment.permitted() else {
      message = "请在系统设置中允许七巧使用辅助功能，再开启按键映射"
      return
    }
    guard
      input.start(
        perform: { [weak self] button in self?.perform(button) ?? false },
        interrupted: { [weak self] in self?.stop("系统中断了映射，已恢复鼠标按键") })
    else {
      message = "系统未允许处理鼠标按键，已保留原操作"
      return
    }
    enabled = true
    message = "编辑完成后即可在其他应用中使用，退出七巧后需重新开启"
  }

  func stop(_ reason: String = "已恢复系统鼠标按键") {
    invalidate()
    enabled = false
    #if !QIQIAO_STORE
    tools.stop()
    #endif
    input.stop()
    if !damaged { message = reason }
  }

  private func perform(_ button: Int) -> Bool {
    guard enabled, !editing, let app = environment.target(), app.pid > 0, app.pid != getpid(),
      !app.id.isEmpty
    else { return false }
    guard environment.permitted(), !environment.hasConflict() else {
      stop("授权变化或其他鼠标增强工具已启动，已恢复系统按键")
      return false
    }
    guard environment.available() else { return false }
    let action = rules.resolved(button, app: app.id)
    #if !QIQIAO_STORE
    if action == nil, let script = tools.script, script.button == button, !tools.busy {
      tools.execute(script.file)
      return true
    }
    #endif
    guard let binding = action, binding != .system else { return false }
    if case .open(let target) = binding { return schedule(target, app: app, button: button) }
    guard case .shortcut(let key) = binding, key.valid else { return false }
    guard !conflict(key) else {
      message = "与七巧快捷键冲突，已保留系统操作"
      return false
    }
    guard
      let down = CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: false)
    else { return false }
    down.flags = key.flags
    up.flags = key.flags
    guard app == environment.target(), enabled, !editing else { return false }
    environment.send(app.pid, down, up)
    return true
  }
}

extension Shortcut {
  func overlapsMouse(_ key: MouseShortcut) -> Bool {
    var flags = 0
    if key.flags.contains(.maskCommand) { flags |= cmdKey }
    if key.flags.contains(.maskShift) { flags |= shiftKey }
    if key.flags.contains(.maskControl) { flags |= controlKey }
    if key.flags.contains(.maskAlternate) { flags |= optionKey }
    if bindings.values.contains(where: { $0.code == UInt32(key.code) && $0.flags == UInt32(flags) })
    {
      return true
    }
    guard flags == optionKey || flags == optionKey | shiftKey else { return false }
    return (cycleRequested && key.code == UInt16(kVK_Tab))
      || cycleBindings.contains {
        Chord(modifier: "⌥", letter: $0.letter).code == UInt32(key.code)
      }
  }
}
