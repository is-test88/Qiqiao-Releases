import Foundation
import Testing

@testable import Qiqiao

@MainActor private func withTriggerDefaults(_ run: (UserDefaults) throws -> Void) throws {
  let name = "qiqiao.tests.shelf.trigger." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  try run(defaults)
}

@Test @MainActor func shelfShakeWorksWithoutSetupAndRespectsOptOut() throws {
  try withTriggerDefaults { defaults in
    let settings = ShelfTriggerSettings(defaults: defaults)
    #expect(settings.enabled && !settings.shift && settings.shake)
    #expect(defaults.object(forKey: "shelf.trigger.shake.v1") == nil)
    settings.shake = false
    #expect(!ShelfTriggerSettings(defaults: defaults).shake)
    #expect(settings.corner == 0 && settings.sensitivity == 1)
    #expect(defaults.object(forKey: "shelf.trigger.shift.v1") == nil)
    settings.sensitivity = 2
    #expect(!settings.enabled)
    settings.shift = true
    #expect(settings.enabled)
    settings.shake = true
    settings.shift = false
    #expect(settings.enabled)
    settings.corner = 4
    settings.shake = false
    #expect(settings.enabled)
    settings.corner = 0
    #expect(!settings.enabled && settings.sensitivity == 2)
    let restored = ShelfTriggerSettings(defaults: defaults)
    #expect(!restored.enabled && restored.sensitivity == 2)
  }
}

@Test @MainActor func shelfTriggerChangesPersistBeforeNotifyingOnce() throws {
  try withTriggerDefaults { defaults in
    let settings = ShelfTriggerSettings(defaults: defaults)
    settings.shake = false
    var snapshots: [[Int]] = []
    settings.changed = {
      let restored = ShelfTriggerSettings(defaults: defaults)
      snapshots.append([
        restored.shift ? 1 : 0, restored.shake ? 1 : 0, restored.sensitivity, restored.corner,
      ])
    }
    settings.shift = false
    settings.shake = false
    settings.sensitivity = 1
    settings.corner = 0
    #expect(snapshots.isEmpty)
    settings.shift = true
    settings.shift = true
    settings.shake = true
    settings.sensitivity = 0
    settings.sensitivity = 0
    for corner in 1...4 { settings.corner = corner }
    settings.corner = 4
    #expect(
      snapshots == [
        [1, 0, 1, 0], [1, 1, 1, 0], [1, 1, 0, 0],
        [1, 1, 0, 1], [1, 1, 0, 2], [1, 1, 0, 3], [1, 1, 0, 4],
      ])
    try withTriggerDefaults { other in
      let isolated = ShelfTriggerSettings(defaults: other)
      #expect(isolated.enabled && isolated.shake && isolated.sensitivity == 1)
    }
  }
}

@Test @MainActor func shelfTriggerInvalidPreferencesStayOff() throws {
  try withTriggerDefaults { defaults in
    defaults.set("true", forKey: "shelf.trigger.shift.v1")
    defaults.set(1, forKey: "shelf.trigger.shake.v1")
    defaults.set(-1, forKey: "shelf.trigger.sensitivity.v1")
    defaults.set(true, forKey: "shelf.trigger.corner.v1")
    let settings = ShelfTriggerSettings(defaults: defaults)
    #expect(!settings.enabled && settings.sensitivity == 1)
    settings.corner = 3
    settings.sensitivity = 2
    var changes = 0
    settings.changed = { changes += 1 }
    settings.corner = Int.max
    settings.corner = -1
    settings.sensitivity = Int.min
    settings.sensitivity = 3
    #expect(changes == 2)
    #expect(!settings.enabled && settings.sensitivity == 1)
    let restored = ShelfTriggerSettings(defaults: defaults)
    #expect(restored.corner == 0 && restored.sensitivity == 1)
    defaults.set(5, forKey: "shelf.trigger.corner.v1")
    defaults.set(3, forKey: "shelf.trigger.sensitivity.v1")
    let invalid = ShelfTriggerSettings(defaults: defaults)
    #expect(invalid.corner == 0 && invalid.sensitivity == 1)
  }
}

@Test @MainActor func shelfSourcePolicySkipsLookupsAndStopsOnDamage() throws {
  try withTriggerDefaults { defaults in
    let settings = ShelfTriggerSettings(defaults: defaults)
    var reads = 0
    let source: () -> String? = {
      reads += 1
      return "demo.Reader"
    }
    let check: (ShelfTriggerSettings) -> Bool = { target in
      target.permitsSource(source())
    }
    settings.shake = false
    let off = check(settings)
    #expect(!off)
    settings.notch = true
    let empty = check(settings)
    #expect(empty)
    #expect(reads == 0)
    var updates = 0
    settings.changed = { updates += 1 }
    #expect(settings.exclusions.add("demo.reader"))
    let excluded = check(settings)
    #expect(!excluded)
    #expect(reads == 1 && updates == 1)
    #expect(!settings.permitsSource(nil))
    settings.exclusions.remove("demo.READER")
    #expect(updates == 2 && settings.permitsSource(nil))
    defaults.set(["bad/path"], forKey: "shelf.trigger.exclusions.v1")
    let restored = ShelfTriggerSettings(defaults: defaults)
    #expect(restored.notch && !restored.enabled)
    let invalid = check(restored)
    #expect(!invalid)
    #expect(reads == 1)
    restored.exclusions.clear()
    #expect(restored.enabled && restored.permitsSource(nil))
  }
}

@Test @MainActor func notchIntentRequiresExplicitOptInAndResetsForChords() throws {
  try withTriggerDefaults { defaults in
    let settings = ShelfTriggerSettings(defaults: defaults)
    let frame = CGRect(x: 0, y: 0, width: 1200, height: 800)
    let left = CGRect(x: 0, y: 770, width: 520, height: 30)
    let right = left.offsetBy(dx: 680, dy: 0)
    var intent = ShelfDragIntent()
    @MainActor func sample(_ time: Double, chord: Bool = false) -> Bool {
      intent.sample(
        point: CGPoint(x: 600, y: 755), frames: [frame], modifiers: chord ? [.command] : [],
        time: time, settings: settings, areas: { _ in (left, right) })
    }
    #expect(!sample(0) && !sample(0.1) && !sample(0.2))
    settings.notch = true
    #expect(!sample(0.3))
    #expect(!sample(0.4, chord: true))
    #expect(!sample(0.5) && !sample(0.6))
    #expect(sample(0.7))
  }
}
