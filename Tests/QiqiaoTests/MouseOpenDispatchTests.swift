import AppKit
import Testing

@testable import Qiqiao

@MainActor private final class OpenDispatchProbe: MouseButtonInput {
  private var action: (@MainActor (Int) -> Bool)?
  var app = MouseButtons.Target(pid: getpid() + 1, id: "test.Editor")
  var permitted = true
  var available = true
  var hasConflict = false
  var opened: [String] = []
  var failOpen = false

  func start(
    perform: @escaping @MainActor (Int) -> Bool,
    interrupted: @escaping @MainActor () -> Void
  ) -> Bool {
    action = perform
    return true
  }

  func stop() { action = nil }
  func press() -> Bool { action?(2) ?? false }

  func makeButtons() -> MouseButtons {
    var environment = MouseButtons.Environment()
    environment.target = { self.app }
    environment.permitted = { self.permitted }
    environment.available = { self.available }
    environment.hasConflict = { self.hasConflict }
    environment.send = { _, _, _ in Issue.record("打开文档时意外发送了快捷键") }
    environment.open = { access, kind in
      #expect(kind == .document)
      self.opened.append(access.url.resolvingSymlinksInPath().path)
      if self.failOpen { throw CocoaError(.fileReadUnknown) }
    }
    return MouseButtons(input: self, environment: environment)
  }
}

@MainActor private func withOpenDispatch(
  _ test: @MainActor (OpenDispatchProbe, MouseButtons, URL) async throws -> Void
) async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appendingPathComponent("original.txt")
  try Data("original".utf8).write(to: file)
  let probe = OpenDispatchProbe()
  let buttons = probe.makeButtons()
  defer { buttons.stop() }
  let target = try MouseOpenTarget.capture(file, kind: .document)
  buttons.set(.open(target), button: 2, app: nil)
  buttons.start()
  try #require(buttons.enabled)
  try await test(probe, buttons, file)
}

@MainActor @Test func mouseOpenDispatchWaitsForResolutionAndCoalescesBusyPresses() async throws {
  try await withOpenDispatch { probe, buttons, file in
    try #require(probe.press())
    _ = probe.press()
    _ = probe.press()
    #expect(probe.opened.isEmpty)
    await buttons.waitForOpen()
    let path = file.resolvingSymlinksInPath().path
    #expect(probe.opened == [path])
    try #require(probe.press())
    await buttons.waitForOpen()
    #expect(probe.opened == [path, path])
  }
}

@MainActor @Test func mouseOpenDispatchRejectsChangedForegroundAndEditing() async throws {
  try await withOpenDispatch { probe, buttons, file in
    let original = probe.app
    // No suspension before the change. The dispatch task must check again after resolving.
    try #require(probe.press())
    probe.app = .init(pid: original.pid + 1, id: original.id)
    await buttons.waitForOpen()
    #expect(probe.opened.isEmpty)
    probe.app = original
    try #require(probe.press())
    buttons.editing = true
    await buttons.waitForOpen()
    #expect(probe.opened.isEmpty)
    #expect(!probe.press())
    buttons.editing = false
    try #require(probe.press())
    await buttons.waitForOpen()
    #expect(probe.opened == [file.resolvingSymlinksInPath().path])
  }
}

@MainActor @Test func mouseOpenDispatchStopsPendingActionAndRechecksBinding() async throws {
  try await withOpenDispatch { probe, buttons, file in
    let other = file.deletingLastPathComponent().appendingPathComponent("other.txt")
    try Data("other".utf8).write(to: other)
    let replacement = try MouseOpenTarget.capture(other, kind: .document)
    try #require(probe.press())
    buttons.stop()
    await buttons.waitForOpen()
    #expect(!buttons.enabled && probe.opened.isEmpty)
    #expect(!probe.press())
    buttons.start()
    try #require(probe.press())
    buttons.set(.open(replacement), button: 2, app: nil)
    await buttons.waitForOpen()
    #expect(probe.opened.isEmpty)
    try #require(probe.press())
    await buttons.waitForOpen()
    #expect(probe.opened == [other.resolvingSymlinksInPath().path])
  }
}

@MainActor @Test func mouseOpenDispatchRechecksPermissionAndSessionBeforeOpening() async throws {
  try await withOpenDispatch { probe, buttons, file in
    try #require(probe.press())
    probe.permitted = false
    await buttons.waitForOpen()
    #expect(probe.opened.isEmpty)
    probe.permitted = true
    if !buttons.enabled { buttons.start() }
    try #require(probe.press())
    probe.available = false
    await buttons.waitForOpen()
    #expect(probe.opened.isEmpty)
    probe.available = true
    if !buttons.enabled { buttons.start() }
    try #require(probe.press())
    probe.hasConflict = true
    await buttons.waitForOpen()
    #expect(probe.opened.isEmpty)
    probe.hasConflict = false
    if !buttons.enabled { buttons.start() }
    try #require(probe.press())
    await buttons.waitForOpen()
    #expect(probe.opened == [file.resolvingSymlinksInPath().path])
  }
}

@MainActor @Test func mouseOpenDispatchRejectsReplacementUntilExplicitReselection() async throws {
  try await withOpenDispatch { probe, buttons, file in
    try #require(probe.press())
    try Data("replaced".utf8).write(to: file, options: .atomic)
    await buttons.waitForOpen()
    #expect(probe.opened.isEmpty)
    let updated = try MouseOpenTarget.capture(file, kind: .document)
    buttons.set(.open(updated), button: 2, app: nil)
    if !buttons.enabled { buttons.start() }
    try #require(probe.press())
    await buttons.waitForOpen()
    #expect(probe.opened == [file.resolvingSymlinksInPath().path])
  }
}

@MainActor @Test func mouseOpenDispatchReleasesBusyStateAfterServiceFailure() async throws {
  try await withOpenDispatch { probe, buttons, file in
    probe.failOpen = true
    try #require(probe.press())
    await buttons.waitForOpen()
    let path = file.resolvingSymlinksInPath().path
    #expect(probe.opened == [path])
    probe.failOpen = false
    if !buttons.enabled { buttons.start() }
    try #require(probe.press())
    await buttons.waitForOpen()
    #expect(probe.opened == [path, path])
  }
}

@MainActor @Test func mouseOpenChoiceStopsOnEditorDismissAndRoundTripsOnlyAfterSaving() async throws {
  let suite = "local.qiqiao.mouse.choices." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  try await withOpenDispatch { probe, buttons, file in
    buttons.load(defaults)
    buttons.editing = true
    buttons.choose(file, kind: .document, button: 2, app: nil)
    #expect(buttons.choosing)
    buttons.editing = false
    buttons.editing = true
    #expect(!buttons.choosing)
    let cancelled = try MouseButtonStore.load(defaults)
    #expect(cancelled.isEmpty)
    buttons.choose(file, kind: .document, button: 3, app: nil)
    await buttons.waitForChoice()
    #expect(buttons.rules.count == 1)
    #expect(buttons.rules.binding(2, app: nil) == nil)
    guard case .open(let target) = buttons.rules.binding(3, app: nil) else {
      Issue.record("未保存用户选择的目标")
      return
    }
    #expect(target.name == file.lastPathComponent)
    buttons.choose(file, kind: .folder, button: 3, app: nil)
    await buttons.waitForChoice()
    let recovered = try MouseButtonStore.load(defaults)
    #expect(recovered.binding(3, app: nil) == .open(target))
    buttons.set(nil, button: 3, app: nil)
    #expect(defaults.object(forKey: MouseButtonStore.key) == nil)
    #expect(probe.opened.isEmpty)
  }
}

@MainActor @Test func mouseOpenCancelsOnActivationEvenWhenForegroundReturns() async throws {
  try await withOpenDispatch { probe, buttons, _ in
    try #require(probe.press())
    buttons.foregroundChanged()
    await buttons.waitForOpen()
    #expect(probe.opened.isEmpty)
    try #require(probe.press())
    await buttons.waitForOpen()
    #expect(probe.opened.count == 1)
  }
}
