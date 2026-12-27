import AppKit
import Testing

@testable import Qiqiao

@Test @MainActor func menuOnlyCommandsDoNotCreateTheWorkspace() throws {
  let app = NSApplication.shared
  let suite = "test.workspace.lifetime." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  func workspaces() -> Set<ObjectIdentifier> {
    Set(app.windows.compactMap { window in
      guard window is Popup, window.styleMask.isSuperset(of: WorkspaceWindow.style) else { return nil }
      return ObjectIdentifier(window)
    })
  }
  let before = workspaces()
  let host = Qiqiao.Host(model: Model(clipDefaults: defaults, menuDefaults: defaults))
  _ = host.statusMenu()
  host.refreshCatalog()
  host.dismiss()
  #expect(workspaces() == before)

  let panel = host.panel
  defer { panel.delegate = nil; panel.close() }
  #expect(workspaces() == before.union([ObjectIdentifier(panel)]))
  #expect(host.panel === panel)
  #expect(panel.delegate === host)
  #expect(panel.dismissAction != nil && panel.closePreview != nil && panel.workspaceCaptureKey != nil)
  #expect(!panel.isVisible && !panel.isReleasedWhenClosed)
}
