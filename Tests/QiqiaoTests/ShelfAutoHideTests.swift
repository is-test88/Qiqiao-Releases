import Foundation
import Testing

@testable import Qiqiao

@MainActor private func withHideDefaults(_ run: (UserDefaults) -> Void) throws {
  let suite = "local.qiqiao.tests.autohide." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  run(defaults)
}

@Test @MainActor func shelfAutoHideDefaultAndIndependentSettings() throws {
  try withHideDefaults { defaults in
    let settings = ShelfAutoHide(defaults: defaults)
    #expect(settings.afterCopy && settings.delay == 0)
    #expect(defaults.object(forKey: "shelf.autoHide.afterCopy.v1") == nil)
    #expect(defaults.object(forKey: "shelf.autoHide.delay.v1") == nil)
    settings.afterCopy = true
    for value in [15, 60, 300, 0] {
      settings.delay = value
      let restored = ShelfAutoHide(defaults: defaults)
      #expect(restored.afterCopy && restored.delay == value)
    }
    settings.afterCopy = false
    settings.delay = 60
    let restored = ShelfAutoHide(defaults: defaults)
    #expect(!restored.afterCopy && restored.delay == 60)
  }
}

@Test @MainActor func shelfAutoHideNotifiesAfterSaveOnlyOnChange() throws {
  try withHideDefaults { defaults in
    let settings = ShelfAutoHide(defaults: defaults)
    var snapshots: [[Int]] = []
    settings.changed = {
      let saved = ShelfAutoHide(defaults: defaults)
      snapshots.append([saved.afterCopy ? 1 : 0, saved.delay])
    }
    settings.delay = 99
    settings.afterCopy = false
    settings.afterCopy = true
    settings.afterCopy = true
    settings.delay = 15
    settings.delay = 15
    settings.delay = Int.max
    settings.delay = Int.min
    #expect(snapshots == [[0, 0], [1, 0], [1, 15], [1, 0]])
  }
}

@Test @MainActor func shelfAutoHideMalformedSettingsStayOff() throws {
  try withHideDefaults { defaults in
    for invalid in ["true", 1, 1.0, ["true"]] as [Any] {
      defaults.set(invalid, forKey: "shelf.autoHide.afterCopy.v1")
      #expect(!ShelfAutoHide(defaults: defaults).afterCopy)
    }
    for invalid in ["15", true, 15.0, 60.1, -1, 30, Int.max] as [Any] {
      defaults.set(invalid, forKey: "shelf.autoHide.delay.v1")
      #expect(ShelfAutoHide(defaults: defaults).delay == 0)
    }
  }
}
