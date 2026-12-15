import SwiftUI
import Testing

@testable import Qiqiao

@MainActor @Test func workspaceRetainsContentAndRejectsLayoutChangesWhileBusy() throws {
  _ = NSApplication.shared
  let model = Model()
  let host = Qiqiao.Host(model: model)
  let panel = host.panel
  let content = NSHostingView(rootView: Panel(model: model))
  panel.isReleasedWhenClosed = false
  panel.contentView = content
  defer { panel.close() }
  #expect(host.statusMenu().item(withTitle: "七巧设置…")?.target === host)
  model.query = "截图"
  host.restorePanelLayout(in: CGSize(width: 1440, height: 900), attaching: content)
  #expect(panel.frame.size == WorkspaceWindow.initial)
  #expect(panel.styleMask.isSuperset(of: WorkspaceWindow.style))
  #expect(host.statusMenu().item(withTitle: "设置与布局") == nil)
  let custom = CGSize(width: 931, height: 595)
  panel.setContentSize(custom)
  model.busy = true
  host.show()
  model.busy = false
  #expect(panel.frame.size == custom)
  #expect(panel.contentView === content)
  #expect(model.query == "截图")
  #expect(panel.level == .normal)
}

@MainActor @Test func workspaceLaunchFitsScreenAndRetainsUserSize() throws {
  _ = NSApplication.shared
  let name = "test.workspace." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  @MainActor func launch(_ size: CGSize) -> Qiqiao.Host {
    let model = Model(menuDefaults: defaults)
    let host = Qiqiao.Host(model: model)
    let content = NSHostingView(rootView: Panel(model: model))
    host.panel.isReleasedWhenClosed = false
    host.restorePanelLayout(in: size, attaching: content)
    host.panel.contentView = content
    #expect(content.sizingOptions.isEmpty)
    #expect(content.frame.size == host.panel.frame.size)
    #expect(host.panel.styleMask.isSuperset(of: WorkspaceWindow.style))
    return host
  }
  let minimum = WorkspaceWindow.minimum
  let large = CGSize(width: 1440, height: 900)
  let narrow = launch(CGSize(width: minimum.width - 1, height: 1000))
  defer { narrow.panel.close() }
  #expect(narrow.panel.frame.size == minimum)
  let short = launch(CGSize(width: 1024, height: minimum.height - 1))
  defer { short.panel.close() }
  #expect(short.panel.frame.size == minimum)
  let fit = launch(minimum)
  defer { fit.panel.close() }
  #expect(fit.panel.frame.size == minimum)
  let next = launch(large)
  defer { next.panel.close() }
  #expect(next.panel.frame.size == WorkspaceWindow.initial)

  // Dragging, unlike a temporary fit to a smaller screen, should survive a relaunch.
  let custom = CGSize(width: 1127, height: 674)
  next.panel.setContentSize(custom)
  let resize = Notification(name: NSWindow.didEndLiveResizeNotification, object: next.panel)
  fit.windowDidEndLiveResize(resize)
  #expect(LaunchOptions(defaults: defaults).preferredWorkspaceSize == nil)
  next.windowDidEndLiveResize(resize)
  let constrained = launch(CGSize(width: 995, height: 610))
  defer { constrained.panel.close() }
  #expect(constrained.panel.frame.size == CGSize(width: 995, height: 610))
  let restored = launch(large)
  defer { restored.panel.close() }
  #expect(restored.panel.frame.size == custom)
}

@MainActor @Test func workspaceUsesAvailableSpaceAndRejectsBrokenPreferences() throws {
  let defaultsName = "test.workspace.fit." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: defaultsName))
  defer { defaults.removePersistentDomain(forName: defaultsName) }
  for invalid: [Any] in [[1000], [true, 600], [1100, -1], ["1200", 650], [1, 2, 3], [1100, Double.infinity]] {
    defaults.set(invalid, forKey: "launch.workspaceSize.v1")
    #expect(LaunchOptions(defaults: defaults).preferredWorkspaceSize == nil)
  }
  func fit(_ width: CGFloat, _ height: CGFloat) -> CGSize? {
    WorkspaceWindow.launchSize(available: CGSize(width: width, height: height), preferred: nil)
  }
  #expect(fit(1200, 700) == WorkspaceWindow.regular)
  #expect(fit(1280, 720) == WorkspaceWindow.initial)
  #expect(fit(1440, 600) == CGSize(width: 1064, height: 560))
  #expect(fit(900, 900) == CGSize(width: 880, height: 632))
  #expect(fit(877, 543) == CGSize(width: 877, height: 543))
}

@MainActor @Test func workspaceRecoversUnreachableControlsAfterRemovingADisplay() throws {
  let primary = CGRect(x: 0, y: 26, width: 1280, height: 734)
  let left = CGRect(x: -1920, y: -200, width: 1920, height: 1040)
  let spanning = CGRect(x: -200, y: 30, width: 1100, height: 650)
  #expect(WorkspaceWindow.recoveredFrame(spanning, visibleFrames: [primary, left]) == nil)
  #expect(WorkspaceWindow.recoveredFrame(spanning, visibleFrames: []) == nil)
  let restored = try #require(WorkspaceWindow.recoveredFrame(spanning, visibleFrames: [primary]))
  #expect(primary.contains(restored))
  #expect(restored.size == spanning.size)
  #expect(WorkspaceWindow.recoveredFrame(restored, visibleFrames: [primary]) == nil)

  let above = CGRect(x: -1820, y: 100, width: 1600, height: 940)
  let moved = try #require(WorkspaceWindow.recoveredFrame(above, visibleFrames: [primary, left]))
  #expect(left.contains(moved))
  let reduced = try #require(WorkspaceWindow.recoveredFrame(above, visibleFrames: [primary]))
  #expect(reduced == primary)
  let narrow = CGRect(x: -860, y: -20, width: 800, height: 480)
  let small = try #require(WorkspaceWindow.recoveredFrame(above, visibleFrames: [narrow]))
  #expect(small.size == WorkspaceWindow.minimum)
  #expect(small.minX == narrow.minX && small.maxY == narrow.maxY)
  #expect(WorkspaceWindow.recoveredFrame(small, visibleFrames: [narrow]) == nil)
  let usable = try #require(WorkspaceWindow.recoveredFrame(small, visibleFrames: [primary, narrow]))
  #expect(primary.contains(usable))
}

@MainActor @Test func workspaceRecoversActionAreaEvenWhenTitleBarRemainsVisible() throws {
  let primary = CGRect(x: 0, y: 26, width: 1280, height: 734)
  let right = primary.offsetBy(dx: primary.width, dy: 0)
  let spanning = CGRect(x: 680, y: 70, width: 1064, height: 632)
  #expect(WorkspaceWindow.recoveredFrame(spanning, visibleFrames: [primary, right]) == nil)
  // A vertically offset display still carries the search field but misses the footer.
  let offset = right.offsetBy(dx: 0, dy: 200)
  let fitted = try #require(WorkspaceWindow.recoveredFrame(spanning, visibleFrames: [primary, offset]))
  #expect(primary.contains(fitted))
  // Unplug the display carrying the search field and bottom-right action.
  let moved = try #require(WorkspaceWindow.recoveredFrame(spanning, visibleFrames: [primary]))
  #expect(primary.contains(moved))
  #expect(moved.size == spanning.size)
  #expect(moved.minY == spanning.minY)
  #expect(WorkspaceWindow.recoveredFrame(moved, visibleFrames: [primary]) == nil)
}

@MainActor @Test func workspaceRecoversFooterAfterResolutionChange() throws {
  let primary = CGRect(x: 0, y: 26, width: 1280, height: 734)
  let frame = CGRect(x: 40, y: -180, width: 1064, height: 880)
  let recovered = try #require(WorkspaceWindow.recoveredFrame(frame, visibleFrames: [primary]))
  #expect(primary.contains(recovered))
  #expect(recovered.width == frame.width && recovered.minX == frame.minX)
  #expect(WorkspaceWindow.recoveredFrame(recovered, visibleFrames: [primary]) == nil)
}

#if DEBUG || PREVIEW_FIXTURES
@Test func workspaceFocusDistinguishesUnavailableDesktopFromWindowFailure() {
  let base = WorkspaceFocusSample(session: true, onConsole: true, locked: nil, displayActive: true,
    asleep: false, loginWindow: false, everActive: false, active: false, key: false, history: true)
  #expect(base.reason == "activation-not-observed")
  for change: (inout WorkspaceFocusSample) -> Void in [
    { $0.session = false }, { $0.onConsole = false }, { $0.locked = true },
    { $0.displayActive = false }, { $0.asleep = true }, { $0.loginWindow = true },
  ] {
    var sample = base
    change(&sample)
    #expect(sample.reason == "desktop-unavailable")
  }
  var sample = base
  sample.everActive = true
  #expect(sample.reason == "activation-lost")
  sample.active = true
  #expect(sample.reason == "panel-not-key")
  sample.key = true
  sample.history = false
  #expect(sample.reason == "history-missing")
  sample.history = true
  #expect(sample.reason == "ready")
}
#endif

@MainActor @Test func workspaceReleasesOnlyOnExplicitCloseAndReopensInPlace() throws {
  _ = NSApplication.shared
  let model = Model()
  let host = Qiqiao.Host(model: model)
  let panel = host.panel
  panel.isReleasedWhenClosed = false
  panel.alphaValue = 0
  defer { panel.orderOut(nil); panel.close() }
  panel.contentView = NSHostingView(rootView: Panel(model: model))
  host.restorePanelLayout(in: CGSize(width: 1440, height: 900), attaching: try #require(panel.contentView as? NSHostingView<Panel>))
  model.configure(.capture)
  let frame = panel.frame
  host.dismiss()
  #expect(panel.contentView is NSHostingView<Panel>)
  #expect(!host.windowShouldClose(panel))
  #expect(panel.contentView == nil)
  host.show()
  #expect(panel.contentView is NSHostingView<Panel>)
  #expect(panel.frame == frame)
  #expect(model.tab == .capture)
}
