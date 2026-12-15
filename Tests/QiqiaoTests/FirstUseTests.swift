import Foundation
import Testing
@testable import Qiqiao

@MainActor @Test func firstUseOffersOnlyMissingPermissionsUntilDismissed() throws {
  let name = "FirstUseTests." + UUID().uuidString
  let preferences = try #require(UserDefaults(suiteName: name))
  defer { preferences.removePersistentDomain(forName: name) }
  for trusted in [true, false] {
    for recording in [true, false] {
      let offered = FirstUse.shouldOffer(preferences, trusted: trusted, recording: recording)
      #expect(offered == (!trusted || !recording))
    }
  }
  preferences.set(true, forKey: FirstUse.seenKey)
  #expect(!FirstUse.shouldOffer(preferences, trusted: false, recording: false))
  #expect(!FirstUse.shouldOffer(preferences, trusted: true, recording: false))
}

import AppKit

@MainActor @Test func firstUseCanDismissAndReopenWithoutDuplicateWindows() throws {
  _ = NSApplication.shared
  let defaults = UserDefaults.standard
  let previous = defaults.object(forKey: FirstUse.seenKey)
  let guide = FirstUse.shared
  defer {
    NSApp.windows.first { $0.delegate === guide }?.close()
    defaults.set(previous, forKey: FirstUse.seenKey)
  }
  defaults.removeObject(forKey: FirstUse.seenKey)
  guide.show()
  guide.show()
  let windows = NSApp.windows.filter { $0.delegate === guide && $0.isVisible }
  #expect(windows.count == 1)
  let window = try #require(windows.first)
  window.performClose(nil)
  #expect(!guide.isVisible)
  #expect(defaults.bool(forKey: FirstUse.seenKey))
  #expect(!FirstUse.shouldOffer(defaults, trusted: false, recording: false))
  guide.show()
  #expect(guide.isVisible)
}
