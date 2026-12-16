import AppKit
import Testing
@testable import Qiqiao

@Test func statusEntryAcceptsHiddenBarButRejectsNotchAndDetachedMonitor() {
  let screen = CGRect(x: -1000, y: 0, width: 1000, height: 800)
  let left = CGRect(x: -1000, y: 770, width: 440, height: 30)
  let right = CGRect(x: -440, y: 770, width: 440, height: 30)
  func fits(_ x: CGFloat, _ y: CGFloat = 775) -> Bool {
    StatusEntry.fits(CGRect(x: x, y: y, width: 24, height: 25), screen: screen, left: left, right: right)
  }
  #expect(fits(-584))
  #expect(!fits(-583))
  #expect(!fits(-441))
  #expect(fits(-440, 805))
  #expect(!fits(50))
  #expect(!fits(.nan))
  #expect(!StatusEntry.fits(.zero, screen: screen, left: nil, right: nil))
  #expect(StatusEntry.fits(left, screen: screen, left: nil, right: nil))
}

@MainActor @Test func startupReopenDefersOnceAndSettingsLeaveCleanly() throws {
  let suite = "test.startup.routing." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let model = Model(menuDefaults: defaults)
  model.busy = true
  var count = 0
  model.whenReady = { count += 1 }
  model.busy = true
  #expect(count == 0)
  model.busy = false
  model.busy = true
  model.busy = false
  #expect(count == 1 && model.whenReady == nil)
  model.query = "登录"
  model.openStartup()
  #expect(model.settings && model.editingStartup && model.query.isEmpty)
  model.select(.mouse)
  #expect(!model.settings && !model.editingStartup)
}
