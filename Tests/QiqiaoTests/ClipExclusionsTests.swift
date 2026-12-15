import Foundation
import Testing

@testable import Qiqiao

@MainActor private func withClipExclusionDefaults(_ run: (UserDefaults) -> Void) throws {
  let name = "qiqiao.tests.clip.exclusions." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  run(defaults)
}

@Test @MainActor func clipExclusionsKeepLegacyValuesAndDoNotChangeShelf() throws {
  try withClipExclusionDefaults { defaults in
    let key = "clipExcluded.v1"
    let legacy = ["org.sample.Editor", "org.sample.editor", "org.sample.Mail"]
    defaults.set(legacy, forKey: key)
    let shelf = ShelfExclusions(defaults: defaults)
    #expect(shelf.add("org.sample.Canvas"))
    let clip = ShelfExclusions(defaults: defaults, clipboard: true)
    #expect(!clip.invalid)
    #expect(clip.identifiers == ["org.sample.Editor", "org.sample.Mail"])
    #expect(defaults.stringArray(forKey: key) == legacy)
    #expect(!clip.allows("ORG.SAMPLE.EDITOR"))
    #expect(clip.allows("org.sample.Editor.Helper"))
    #expect(clip.allows("org.sample.Canvas"))
    #expect(shelf.allows("org.sample.Editor"))
    var snapshots: [[String]] = []
    clip.changed = {
      snapshots.append(ShelfExclusions(defaults: defaults, clipboard: true).identifiers)
    }
    #expect(!clip.add("ORG.SAMPLE.MAIL"))
    clip.remove("org.sample.mail")
    #expect(clip.add("org.sample.Viewer"))
    clip.clear()
    #expect(
      snapshots == [
        ["org.sample.Editor"], ["org.sample.Editor", "org.sample.Viewer"], [],
      ])
    #expect(defaults.object(forKey: key) == nil)
    #expect(!ShelfExclusions(defaults: defaults).allows("org.sample.canvas"))
  }
}

@Test @MainActor func clipExclusionsProtectUnknownAndBuiltInSourcesAfterReset() throws {
  try withClipExclusionDefaults { defaults in
    let shelf = ShelfExclusions(defaults: defaults)
    let clip = ShelfExclusions(defaults: defaults, clipboard: true)
    let denied: [String?] = [
      nil, "", ".invalid", "org..example", "file:///a", "/Applications/Editor.app", "org bad",
      "com.apple.Passwords", "com.apple.PASSWORDS.Helper", "com.1Password.1password",
      "com.bitWARDEN.desktop", "org.KeePassXC.keepassxc",
    ]
    for id in denied {
      #expect(!clip.allows(id))
      #expect(shelf.allows(id))
    }
    #expect(clip.allows("com.apple.TextEdit"))
    #expect(clip.add("com.apple.TextEdit"))
    clip.clear()
    for id in denied { #expect(!clip.allows(id)) }
    #expect(clip.allows("com.apple.TextEdit"))
  }
}

@Test @MainActor func clipExclusionsRequireExplicitRecoveryFromCorruptPreferences() throws {
  try withClipExclusionDefaults { defaults in
    let key = "clipExcluded.v1"
    for raw in [false, "org.editor", ["org.editor", 42], ["org.editor", "/a"]] as [Any] {
      defaults.set(raw, forKey: key)
      let clip = ShelfExclusions(defaults: defaults, clipboard: true)
      #expect(clip.invalid && !clip.allows("org.reader"))
      #expect(ShelfExclusions(defaults: defaults).allows(nil))
      #expect(!clip.add("org.reader"))
      clip.remove("org.editor")
      #expect(ShelfExclusions(defaults: defaults, clipboard: true).invalid)
      clip.clear()
      let restored = ShelfExclusions(defaults: defaults, clipboard: true)
      #expect(!restored.invalid && restored.allows("org.reader"))
      #expect(!restored.allows(nil) && !restored.allows("com.apple.Passwords"))
    }
  }
}
