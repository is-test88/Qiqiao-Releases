import Foundation
import Testing

@testable import Qiqiao

private func withBindingDefaults(_ test: (UserDefaults) throws -> Void) throws {
  let suite = "CycleBindingTests." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  try test(defaults)
}

@Test func cycleWindowFiltersRemainAvailableToAdditionalShortcuts() {
  let windows = CycleBinding(letter: "W", appsOnly: false, order: .title)
  let apps = CycleBinding(letter: "A", appsOnly: true, order: .name)
  let appearance = CycleAppearance(appsOnly: true)
  #expect(appearance.usesWindowFilters(authorized: true, bindings: [apps, windows]))
  #expect(!appearance.usesWindowFilters(authorized: true, bindings: [apps]))
  #expect(!appearance.usesWindowFilters(authorized: false, bindings: [windows]))
  #expect(CycleAppearance().usesWindowFilters(authorized: true, bindings: []))
}

@Test func cycleBindingsRoundTripAllLettersAndRawOrdersInUserOrder() throws {
  try withBindingDefaults { defaults in
    #expect(try CycleBinding.load(defaults).isEmpty)
    let orders = CycleOrder.allCases
    let bindings = Array("ZYXWVUTSRQPONMLKJIHGFEDCBA").enumerated().map { i, letter in
      CycleBinding(letter: String(letter), appsOnly: i.isMultiple(of: 2), order: orders[i % orders.count])
    }
    try CycleBinding.save(bindings, to: defaults)
    #expect(try CycleBinding.load(defaults) == bindings)
    let bytes = try #require(defaults.data(forKey: "windowCycle.bindings.v1"))
    let doc = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    #expect(doc["version"] as? Int == 1)
    let items = try #require(doc["bindings"] as? [[String: Any]])
    #expect(items.compactMap { $0["order"] as? String } == bindings.map { $0.order.rawValue })
    try CycleBinding.save([], to: defaults)
    #expect(try CycleBinding.load(defaults).isEmpty)
  }
}

@Test func cycleBindingsRejectInvalidInputWithoutChangingPriorData() throws {
  try withBindingDefaults { defaults in
    let valid = CycleBinding(letter: "A", appsOnly: true, order: .recent)
    try CycleBinding.save([valid], to: defaults)
    let original = try #require(defaults.data(forKey: CycleBinding.key))
    for letter in ["A", "a", "", "AB", " B", "1", "Ａ", "界", "B\u{301}", "\n"] {
      let invalid = CycleBinding(letter: letter, appsOnly: false, order: .title)
      #expect(throws: CycleBinding.Failure.invalid) { try CycleBinding.save([valid, invalid], to: defaults) }
    }
    #expect(throws: CycleBinding.Failure.invalid) {
      try CycleBinding.save(Array(repeating: valid, count: 27), to: defaults)
    }
    #expect(defaults.data(forKey: CycleBinding.key) == original)
  }
}

@Test func cycleBindingsProtectDamagedAndFuturePreferencesUntilExplicitReset() throws {
  try withBindingDefaults { defaults in
    defaults.set("title", forKey: CycleOrder.key)
    let key = CycleBinding.key
    let future = Data(#"{"bindings":[],"version":2}"#.utf8)
    defaults.set(future, forKey: key)
    #expect(throws: CycleBinding.Failure.newer) { try CycleBinding.save([], to: defaults) }
    #expect(defaults.data(forKey: key) == future)
    let bad = [
      #"{"bindings":[],"version":0}"#,
      #"{"bindings":[],"version":1,"version":1}"#,
      #"{"bindings":[],"extra":true,"version":1}"#,
      #"{"bindings":[{"appsOnly":false,"letter":"A","order":"unknown"}],"version":1}"#,
      #"{"bindings":[{"appsOnly":false,"letter":"a","order":"front"}],"version":1}"#,
      #"{"bindings":[{"appsOnly":1,"letter":"B","order":"front"}],"version":1}"#,
    ]
    for bytes in bad.map({ Data($0.utf8) }) + [Data(), Data([0xff]), Data(count: 16_385)] {
      defaults.set(bytes, forKey: key)
      #expect(throws: CycleBinding.Failure.damaged) { try CycleBinding.load(defaults) }
      #expect(throws: CycleBinding.Failure.damaged) { try CycleBinding.save([], to: defaults) }
      #expect(defaults.data(forKey: key) == bytes)
    }
    defaults.set("invalid", forKey: key)
    #expect(throws: CycleBinding.Failure.damaged) { try CycleBinding.save([], to: defaults) }
    #expect(defaults.string(forKey: key) == "invalid")
    CycleBinding.reset(defaults)
    #expect(defaults.object(forKey: key) == nil)
    #expect(defaults.string(forKey: CycleOrder.key) == "title")
    try CycleBinding.save([], to: defaults)
  }
}
