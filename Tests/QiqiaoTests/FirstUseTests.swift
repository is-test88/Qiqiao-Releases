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
  let guide = FirstUse()
  defer {
    NSApp.windows.first { $0.delegate === guide }?.close()
    defaults.set(previous, forKey: FirstUse.seenKey)
  }
  defaults.removeObject(forKey: FirstUse.seenKey)
  let window = guide.prepareWindow()
  #expect(guide.prepareWindow() === window)
  #expect(!window.isVisible)
  var starts = 0
  guide.onStart = {
    #expect(!guide.isVisible)
    #expect(guide.window == nil)
    starts += 1
  }
  defer { guide.onStart = {} }
  guide.finish(ready: true)
  guide.finish(ready: true)
  #expect(starts == 1)
  #expect(defaults.bool(forKey: FirstUse.seenKey))
  #expect(!FirstUse.shouldOffer(defaults, trusted: false, recording: false))
  let reopened = guide.prepareWindow()
  #expect(reopened !== window)
  guide.finish(ready: false)
  #expect(guide.window == nil)
  #expect(starts == 1)
  guide.prepareWindow().performClose(nil)
  #expect(guide.window == nil)
  #expect(starts == 1)
}
