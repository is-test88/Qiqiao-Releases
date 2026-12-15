import Foundation
import Testing

@testable import Qiqiao

@Test func mouseButtonRulesSeparateGlobalMiddleAndApplicationOverrides() throws {
  var rules = MouseButtonRules()
  try rules.set(.shortcut(.copy), button: 2, app: nil)
  try rules.set(.system, button: 31, app: nil)
  try rules.set(.shortcut(.copy), button: 3, app: "Test.Z")
  try rules.set(.system, button: 2, app: "test.z")
  try rules.set(.shortcut(.copy), button: 31, app: "org.test_A-b")
  #expect(rules.count == 5 && rules.apps == ["org.test_a-b", "test.z"])
  #expect(rules.buttons(app: nil) == [2, 31])
  #expect(rules.buttons(app: "TEST.Z") == [2, 3])
  #expect(rules.binding(2, app: "other.app") == nil)
  #expect(rules.resolved(2, app: "other.app") == .shortcut(.copy))
  #expect(rules.resolved(2, app: "TEST.z") == .system)
  #expect(rules.resolved(3, app: "other.app") == nil)
  #expect(rules.resolved(31, app: "org.TEST_a-B") == .shortcut(.copy))
  #expect(rules.resolved(31, app: "test.z") == .system)
  try rules.set(nil, button: 2, app: "TEST.Z")
  #expect(rules.resolved(2, app: "test.z") == .shortcut(.copy))
  try rules.set(nil, button: 3, app: "test.z")
  #expect(rules.apps == ["org.test_a-b"] && rules.count == 3)
  try rules.set(nil, button: 2, app: nil)
  #expect(rules.resolved(2, app: "test.z") == nil)
}

@Test func mouseButtonRulesNeverMapLeftRightOrUnknownForegroundIdentifiers() throws {
  var rules = MouseButtonRules()
  try rules.set(.shortcut(.copy), button: 2, app: nil)
  let original = rules
  for button in [Int.min, -1, 0, 1, 32, Int.max] {
    #expect(throws: (any Error).self) { try rules.set(.shortcut(.copy), button: button, app: nil) }
    #expect(rules.resolved(button, app: "test.app") == nil)
  }
  for app in ["", " ", " test", "test\n", ".app", "app.", "a..b", "/bin/app",
              "test:a", "app\u{0}", "测试", String(repeating: "a", count: 256)] {
    #expect(throws: (any Error).self) { try rules.set(nil, button: 2, app: app) }
    #expect(rules.binding(2, app: app) == nil && rules.buttons(app: app).isEmpty)
    #expect(rules.resolved(2, app: app) == nil)
  }
  let invalid = MouseShortcut(code: 8, modifiers: 0)
  #expect(throws: (any Error).self) { try rules.set(.shortcut(invalid), button: 2, app: nil) }
  #expect(rules == original)
  for button in 2...31 {
    try rules.set(.system, button: button, app: nil)
  }
  #expect(rules.buttons(app: nil) == Array(2...31))
}

@Test func mouseButtonRulesAtLimitStillAllowReplacementAndDeletion() throws {
  var rules = MouseButtonRules()
  for index in 0..<MouseButtonRules.limit {
    try rules.set(.system, button: 2, app: "test.\(index)")
  }
  #expect(throws: (any Error).self) { try rules.set(.system, button: 3, app: nil) }
  try rules.set(.shortcut(.copy), button: 2, app: "Test.0")
  #expect(rules.count == MouseButtonRules.limit)
  try rules.set(nil, button: 2, app: "TEST.1")
  try rules.set(.system, button: 3, app: nil)
  let bytes = try JSONEncoder().encode(rules)
  #expect(try JSONDecoder().decode(MouseButtonRules.self, from: bytes) == rules)
}

private final class MouseButtonDefaults: UserDefaults {
  var locked = false

  override func set(_ value: Any?, forKey key: String) {
    if !locked { super.set(value, forKey: key) }
  }

  override func removeObject(forKey key: String) {
    if !locked { super.removeObject(forKey: key) }
  }
}

@MainActor private func withMouseButtonDefaults(
  _ body: (MouseButtonDefaults, MouseButtonRules) throws -> Void
) throws {
  let suite = "test.mouse.buttons." + UUID().uuidString
  let prefs = try #require(MouseButtonDefaults(suiteName: suite))
  defer {
    prefs.locked = false
    prefs.removePersistentDomain(forName: suite)
  }
  var rules = MouseButtonRules()
  try rules.set(.shortcut(.copy), button: 2, app: nil)
  try rules.set(.system, button: 2, app: "test.editor")
  try body(prefs, rules)
}

@MainActor @Test func mouseButtonStoreSavesStableBytesAndVerifiesWritesAndRemoval() throws {
  try withMouseButtonDefaults { prefs, rules in
    let key = MouseButtonStore.key
    prefs.set("keep", forKey: "other")
    #expect(try MouseButtonStore.load(prefs).isEmpty)
    try MouseButtonStore.save(rules, to: prefs)
    let saved = try #require(prefs.data(forKey: key))
    #expect(try MouseButtonStore.load(prefs) == rules)
    var reversed = MouseButtonRules()
    try reversed.set(.system, button: 2, app: "Test.Editor")
    try reversed.set(.shortcut(.copy), button: 2, app: nil)
    try MouseButtonStore.save(reversed, to: prefs)
    #expect(prefs.data(forKey: key) == saved)
    prefs.locked = true
    try reversed.set(nil, button: 2, app: "test.editor")
    #expect(throws: (any Error).self) { try MouseButtonStore.save(reversed, to: prefs) }
    #expect(throws: (any Error).self) { try MouseButtonStore.clear(prefs) }
    #expect(try MouseButtonStore.load(prefs) == rules)
    prefs.locked = false
    try MouseButtonStore.save(MouseButtonRules(), to: prefs)
    #expect(prefs.object(forKey: key) == nil && prefs.string(forKey: "other") == "keep")
  }
}

@MainActor @Test func mouseButtonStoreBlocksMalformedDataUntilExplicitClear() throws {
  try withMouseButtonDefaults { prefs, rules in
    let key = MouseButtonStore.key
    try MouseButtonStore.save(rules, to: prefs)
    let saved = try #require(prefs.data(forKey: key))
    let text = String(decoding: saved, as: UTF8.self)
    var corrupt = [Data(), Data([0xff]), Data(repeating: 0, count: MouseButtonStore.maxBytes + 1)]
    for (field, replacement) in [
      (#""version":1"#, #""version":0"#),
      (#""version":1"#, #""version":2"#), // A shortcut-only document must remain v1.
      (#""version":1"#, #""version":3"#),
      (#""version":1"#, #""version":1,"version":1"#),
      (#""version":1"#, #""version":1,"active":true"#),
      (#""code":8"#, #""code":12"#),
      (#""button":2"#, #""button":0"#),
      (#""button":2"#, #""button":1"#),
      (#""button":2"#, #""button":32"#),
      (#""button":2"#, #""button":2.0"#),
      (#""app":"test.editor""#, #""app":"Test.Editor""#),
      (#""app":"test.editor""#, #""app":"test..editor""#),
      (#""app":"test.editor","#, ""),
    ] {
      let bad = text.replacingOccurrences(of: field, with: replacement)
      try #require(bad != text)
      corrupt.append(Data(bad.utf8))
    }
    for bytes in corrupt {
      prefs.set(bytes, forKey: key)
      #expect(throws: (any Error).self) { try MouseButtonStore.load(prefs) }
      #expect(throws: (any Error).self) { try MouseButtonStore.save(rules, to: prefs) }
      #expect(throws: (any Error).self) { try MouseButtonStore.save(MouseButtonRules(), to: prefs) }
      #expect(prefs.data(forKey: key) == bytes)
    }
    prefs.set("invalid", forKey: key)
    #expect(throws: (any Error).self) { try MouseButtonStore.save(rules, to: prefs) }
    #expect(prefs.string(forKey: key) == "invalid")
    try MouseButtonStore.clear(prefs)
    #expect(try MouseButtonStore.load(prefs).isEmpty)
  }
}

@MainActor @Test func mouseButtonStoreUpgradesOnlyWhileOpenActionsExist() throws {
  let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appendingPathComponent("示例.txt", isDirectory: false)
  let original = Data("本地测试".utf8)
  try original.write(to: file, options: .withoutOverwriting)
  let target = try MouseOpenTarget.capture(file, kind: .document)
  try #require(target.valid)

  try withMouseButtonDefaults { prefs, shortcuts in
    let key = MouseButtonStore.key
    let legacy = Data(#"{"entries":[{"binding":{"shortcut":{"_0":{"code":8,"modifiers":1048576}}},"button":2},{"app":"test.editor","binding":{"system":{}},"button":2}],"version":1}"#.utf8)
    prefs.set(legacy, forKey: key)
    var rules = try MouseButtonStore.load(prefs)
    #expect(rules == shortcuts)
    try rules.set(.open(target), button: 2, app: nil)
    try rules.set(.open(target), button: 3, app: "Test.Editor")
    try MouseButtonStore.save(rules, to: prefs)
    let current = try #require(prefs.data(forKey: key))
    let document = try #require(JSONSerialization.jsonObject(with: current) as? [String: Any])
    #expect(document["version"] as? Int == 2)
    let restored = try MouseButtonStore.load(prefs)
    #expect(restored == rules)
    #expect(restored.resolved(2, app: "test.reader") == .open(target))
    #expect(restored.resolved(2, app: "test.editor") == .system)
    #expect(restored.resolved(3, app: "TEST.editor") == .open(target))
    #expect(restored.resolved(2, app: "") == nil)

    let text = String(decoding: current, as: UTF8.self)
    for (field, replacement) in [
      (#""version":2"#, #""version":1"#),
      (#""version":2"#, #""version":3"#),
      (#""open":{"#, #""open":{"unknown":1,"#),
    ] {
      let bad = Data(text.replacingOccurrences(of: field, with: replacement).utf8)
      try #require(bad != current)
      prefs.set(bad, forKey: key)
      #expect(throws: (any Error).self) { try MouseButtonStore.load(prefs) }
      #expect(throws: (any Error).self) { try MouseButtonStore.save(shortcuts, to: prefs) }
      #expect(prefs.data(forKey: key) == bad)
    }
    prefs.set(current, forKey: key)
    try rules.set(.shortcut(.copy), button: 2, app: nil)
    try MouseButtonStore.save(rules, to: prefs)
    #expect(try MouseButtonStore.load(prefs).resolved(3, app: "test.editor") == .open(target))
    try rules.set(nil, button: 3, app: "test.editor")
    try MouseButtonStore.save(rules, to: prefs)
    #expect(prefs.data(forKey: key) == legacy)
  }
  #expect(try Data(contentsOf: file) == original)
}

@MainActor @Test func mouseButtonStoreProtectsFutureActionTypesUntilExplicitClear() throws {
  try withMouseButtonDefaults { prefs, rules in
    let key = MouseButtonStore.key
    let future = Data(#"{"entries":[{"binding":{"futureAction":{}},"button":2}],"version":3}"#.utf8)
    prefs.set(future, forKey: key)
    do {
      _ = try MouseButtonStore.load(prefs)
      Issue.record("未来版本不能按当前规则解释")
    } catch {
      #expect(error.localizedDescription.contains("新版"))
    }
    #expect(throws: (any Error).self) { try MouseButtonStore.save(rules, to: prefs) }
    #expect(throws: (any Error).self) { try MouseButtonStore.save(MouseButtonRules(), to: prefs) }
    #expect(prefs.data(forKey: key) == future)
    try MouseButtonStore.clear(prefs)
    try MouseButtonStore.save(rules, to: prefs)
    #expect(try MouseButtonStore.load(prefs) == rules)
  }
}
