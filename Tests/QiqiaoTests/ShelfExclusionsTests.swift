import Foundation
import Testing

@testable import Qiqiao

@MainActor private func withExclusionDefaults(_ run: (UserDefaults) throws -> Void) throws {
  let name = "qiqiao.tests.shelf.exclusions." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  try run(defaults)
}

@Test @MainActor func shelfExclusionsRespectUnknownSourcesAndCase() throws {
  try withExclusionDefaults { defaults in
    let rules = ShelfExclusions(defaults: defaults)
    #expect(rules.allows(nil) && rules.allows(""))
    var snapshots: [[String]] = []
    rules.changed = { snapshots.append(ShelfExclusions(defaults: defaults).identifiers) }
    #expect(rules.add("org.example.Editor"))
    #expect(!rules.add("ORG.EXAMPLE.editor"))
    #expect(!rules.allows("org.example.editor"))
    #expect(!rules.allows(nil) && !rules.allows(""))
    #expect(!rules.allows("/Applications/Editor.app"))
    #expect(rules.allows("org.example.Editor.Helper"))
    #expect(rules.add("org.example.Other"))
    let restored = ShelfExclusions(defaults: defaults)
    #expect(!restored.allows("ORG.EXAMPLE.OTHER"))
    rules.remove("org.example.missing")
    rules.remove("ORG.EXAMPLE.OTHER")
    rules.clear()
    rules.clear()
    #expect(rules.allows(nil))
    #expect(
      snapshots == [
        ["org.example.Editor"], ["org.example.Editor", "org.example.Other"], ["org.example.Editor"],
        [],
      ])
  }
}

@Test @MainActor func shelfExclusionsNeverSavePathsOrMalformedIDs() throws {
  try withExclusionDefaults { defaults in
    let rules = ShelfExclusions(defaults: defaults)
    for id in [
      "", " ", " org.editor", "file:///a", "/Applications/Editor.app", "a..b", ".a", "a.", "a\nb",
    ] {
      #expect(!rules.add(id))
    }
    #expect(defaults.object(forKey: "shelf.trigger.exclusions.v1") == nil)
  }
}

@Test @MainActor func shelfExclusionsRequireExplicitResetOnCorruption() throws {
  try withExclusionDefaults { defaults in
    let key = "shelf.trigger.exclusions.v1"
    let malformed: [Any] = [true, "org.editor", ["org.editor", 7], ["org.editor", "/a"]]
    for value in malformed {
      defaults.set(value, forKey: key)
      let rules = ShelfExclusions(defaults: defaults)
      #expect(rules.invalid && rules.identifiers.isEmpty)
      #expect(!rules.allows(nil) && !rules.allows("org.other"))
      #expect(!rules.add("org.other"))
      rules.remove("org.editor")
      #expect(ShelfExclusions(defaults: defaults).invalid)
      rules.clear()
      #expect(!rules.invalid && rules.allows(nil))
      #expect(ShelfExclusions(defaults: defaults).allows("org.other"))
    }
  }
}
