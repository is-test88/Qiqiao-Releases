import AppKit
import Testing

@testable import Qiqiao

@MainActor @Suite(.serialized) struct ApplicationQuitTests {
  private final class Fake: ApplicationQuit.Application {
    var processIdentifier = getpid() + 100
    var bundleIdentifier: String? = "example.editor"
    var localizedName: String? = "草稿"
    var launchDate: Date? = Date(timeIntervalSince1970: 12345)
    var activationPolicy: NSApplication.ActivationPolicy = .regular
    var isTerminated = false
    var requests = 0
    var accepts = true
    var onRequest: () -> Void = {}

    func isEqual(_ object: Any?) -> Bool { self === (object as? Fake) }
    func terminate() -> Bool {
      requests += 1
      onRequest()
      return accepts
    }
    var row: Target {
      var result = Target(
        pid: processIdentifier, name: localizedName ?? "", detail: "文档",
        appOnly: false, bundle: bundleIdentifier ?? "")
      result.launched = launchDate
      return result
    }
  }

  @Test func refusesUnsafeTargets() async {
    let app = Fake()
    for id in [
      "com.apple.Finder", "com.apple.dock", "com.apple.WindowServer",
      "com.apple.loginwindow", "com.apple.SystemUIServer", "com.apple.controlcenter", "",
    ] {
      app.bundleIdentifier = id
      _ = await ApplicationQuit.perform(app.row, using: { _ in app }, timeout: .zero)
    }
    app.bundleIdentifier = "example.editor"
    for pid in [getpid(), 0, -1, 1] {
      app.processIdentifier = pid
      _ = await ApplicationQuit.perform(app.row, using: { _ in app }, timeout: .zero)
    }
    #expect(app.requests == 0)
  }

  @Test func requiresCompleteMatchingIdentity() async {
    let app = Fake()
    let row = app.row
    func reject() async {
      _ = await ApplicationQuit.perform(row, using: { _ in app }, timeout: .zero)
      #expect(app.requests == 0)
    }
    app.processIdentifier += 1
    await reject()
    app.processIdentifier = row.pid
    app.bundleIdentifier = "example.replacement"
    await reject()
    app.bundleIdentifier = row.bundle
    app.localizedName = "更名"
    await reject()
    app.localizedName = row.name
    app.launchDate = nil
    await reject()
    _ = await ApplicationQuit.perform(app.row, using: { _ in app }, timeout: .zero)
    app.launchDate = row.launched?.addingTimeInterval(0.001)
    await reject()
    app.launchDate = row.launched
    app.activationPolicy = .accessory
    await reject()
    app.activationPolicy = .regular
    app.isTerminated = true
    await reject()
  }

  @Test func replacementBeforeDispatchIsNeverContacted() async {
    let original = Fake()
    let replacement = Fake()
    var reads = 0
    _ = await ApplicationQuit.perform(
      original.row,
      using: { _ in
        reads += 1
        return reads == 1 ? original : replacement
      }, timeout: .zero)
    #expect(original.requests == 0 && replacement.requests == 0)
  }

  @Test func denialAndWaitingForSaveAreNotSuccess() async {
    let app = Fake()
    app.accepts = false
    let denied = await ApplicationQuit.perform(app.row, using: { _ in app }, timeout: .zero)
    #expect(denied.contains("保存") && app.requests == 1)
    let waiting = Fake()
    let timeout = await ApplicationQuit.perform(
      waiting.row, using: { _ in waiting }, timeout: .zero)
    #expect(timeout.contains("保存") && waiting.requests == 1)
  }

  @Test func requiresOriginalExitAndRechecksPID() async {
    let app = Fake()
    let replacement = Fake()
    var checks = 0
    app.onRequest = { [weak app] in app?.isTerminated = true }
    let message = await ApplicationQuit.perform(
      app.row,
      using: { _ in
        if app.isTerminated {
          checks += 1
          return replacement
        }
        return app
      }, timeout: .seconds(1))
    #expect(message == "应用已退出" && checks >= 2)
    #expect(app.requests == 1 && replacement.requests == 0)
  }

  @Test func vanishedLookupAloneCannotConfirmExit() async {
    let original = Fake()
    let message = await ApplicationQuit.perform(
      original.row, using: { _ in original.requests == 0 ? original : nil },
      timeout: .milliseconds(120))
    #expect(message.contains("保存") && original.requests == 1)
  }

  @Test func cancellationDoesNotResend() async {
    let app = Fake()
    let before = Task {
      await ApplicationQuit.perform(app.row, using: { _ in app }, timeout: .zero)
    }
    before.cancel()
    _ = await before.value
    #expect(app.requests == 0)
    let pending = Task {
      await ApplicationQuit.perform(app.row, using: { _ in app }, timeout: .seconds(1))
    }
    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
    while app.requests == 0 && ContinuousClock.now < deadline { await Task.yield() }
    _ = await ApplicationQuit.perform(app.row, using: { _ in app }, timeout: .zero)
    pending.cancel()
    let result = await pending.value
    #expect(app.requests == 1 && result.contains("停止等待"))
  }
}
