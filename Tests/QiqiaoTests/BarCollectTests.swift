import Foundation
import Testing

@testable import Qiqiao

private func collectRow(_ bundle: String, _ name: String = "工具", appOnly: Bool = false) -> Target {
  Target(pid: 41, name: name, detail: "状态图标", appOnly: appOnly, bundle: bundle)
}

private let collectRules = BarRules([
  "arrOfAlwaysDisplay": [
    "甲 >>> app.a", "离线 >>> app.offline", "保密 >>> app.secret", "乙 >>> app.b", "旧项 >>> app.old",
  ],
  "arrOfNormalHidden": ["旧项 >>> app.old", "旧项副图标 >>> app.old"],
  "arrOfForEverHidden": ["保密 >>> app.secret"],
])

@Test func barCollectPreservesOrderPrivateAndOfflineRules() throws {
  let rows = [
    collectRow("app.b"), collectRow("APP.SECRET"), collectRow("app.a"),
    collectRow("app.old"), collectRow("app.new", appOnly: true),
  ]
  let next = try collectRules.collecting(rows)
  #expect(next.section("app.a") == .always)
  #expect(next.section("app.b") == .always)
  #expect(next.section("app.new") == .ordinary)
  #expect(next.section("app.secret") == .privateItems)
  #expect(next.hidden == collectRules.hidden)
  #expect(next.contains("app.offline") && next.section("app.offline") == .always)
  let merged = next.merge(live: [], running: [])
  #expect(merged.map(\.bundle) == ["app.a", "app.offline", "app.secret", "app.b", "app.old", "app.new"])
  #expect(merged.allSatisfy { $0.pid == 0 })
  let data = try next.encoded()
  let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
  let entries = try #require(plist as? [String: [String]])
  #expect(entries["arrOfForEverHidden"] == ["保密 >>> app.secret"])
  #expect(entries["arrOfNormalHidden"]?.prefix(2).map { $0 } == ["旧项 >>> app.old", "旧项副图标 >>> app.old"])
  #expect(try BarRules.decode(data) == next)
  #expect(try next.collecting(rows) == next)
  #expect(try collectRules.collecting([]) == collectRules)
}

@Test func barCollectDeduplicatesRealIconsAndApplicationFallbacksByBundle() throws {
  let rows = [
    collectRow("app.one", "主图标"), collectRow("APP.ONE", "副图标"),
    collectRow("App.One", appOnly: true), collectRow("app.two", appOnly: true),
  ]
  let result = try BarRules().collecting(rows)
  #expect(result.normal.map { $0.lowercased() } == ["app.one", "app.two"])
  let plist = try PropertyListSerialization.propertyList(from: result.encoded(), format: nil)
  let entries = try #require(plist as? [String: [String]])
  #expect(entries["arrOfNormalHidden"]?.count == 2)
  #expect(try result.collecting(Array(rows.reversed())) == result)
}

private func collectBatch(_ rows: [Target], in library: inout BarLibrary) throws {
  try library.change { layouts in
    let next = try (layouts.selected?.rules ?? BarRules()).collecting(rows)
    layouts.replaceSelected(with: next)
  }
}

@Test func barCollectUndoRestoresEntireSelectionInOneStep() throws {
  var profiles = BarProfiles()
  let other = profiles.add(name: "另一方案", rules: BarRules())
  let selected = profiles.add(name: "正在使用", rules: collectRules)
  var library = BarLibrary(layouts: profiles)
  let rows = [collectRow("app.c"), collectRow("app.d")]
  try collectBatch(rows, in: &library)
  #expect(library.canUndo)
  #expect(library.layouts.profiles.first == other)
  #expect(library.layouts.selected?.id == selected.id)
  #expect(library.layouts.selected?.rules.section("app.d") == .ordinary)
  let revision = library.revision
  try collectBatch(rows, in: &library)
  #expect(library.revision == revision)
  library.undo()
  #expect(!library.canUndo)
  #expect(library.layouts.selected == selected)
  #expect(library.layouts.profiles == profiles.profiles)
}

@Test func barCollectRejectsEntireInvalidOrOversizeBatch() throws {
  let initial = BarRules(["arrOfNormalHidden": (0..<1023).map { "工具 >>> app.old.\($0)" }])
  let first = collectRow("app.first")
  let full = try initial.collecting([first, collectRow("APP.FIRST")])
  #expect(full.normal.count == 1024)
  #expect(try BarRules.decode(full.encoded()) == full)
  #expect(throws: (any Error).self) { try initial.collecting([first, collectRow("app.excess")]) }
  var profiles = BarProfiles()
  profiles.add(name: "原方案", rules: collectRules)
  var library = BarLibrary(layouts: profiles)
  let revision = library.revision
  for invalid in [
    collectRow(""), collectRow("bad >>> bundle"), collectRow(">>> app.offline"),
    collectRow("app.\ninvalid"), collectRow("app.large", String(repeating: "长", count: 400)),
  ] {
    #expect(throws: (any Error).self) { try collectBatch([first, invalid], in: &library) }
    #expect(library.revision == revision)
    #expect(library.layouts.selected == profiles.selected)
    #expect(!library.canUndo)
  }
}

@Test func barCollectRetainsLinkedLabelsAndImplicitPrivateOrder() throws {
  let linked = ["主图标 >>> app.link", "副图标 >>> app.link"]
  let original = BarRules([
    "arrOfAlwaysDisplay": linked,
    "arrOfNormalHidden": ["旧项 >>> app.old"],
    "arrOfForEverHidden": ["保密 >>> app.secret"],
  ])
  let next = try original.collecting([collectRow("APP.LINK"), collectRow("app.new")])
  let plist = try PropertyListSerialization.propertyList(from: next.encoded(), format: nil)
  let entries = try #require(plist as? [String: [String]])
  #expect(entries["arrOfNormalHidden"] == ["旧项 >>> app.old", "工具 >>> app.new"])
  #expect(entries["arrOfAlwaysDisplay"]?.prefix(2).map { $0 } == linked)
  let order = next.merge(live: [], running: []).map(\.bundle)
  #expect(order == ["app.link", "app.old", "app.secret", "app.new"])
  let crowded = BarRules([
    "arrOfAlwaysDisplay": linked,
    "arrOfNormalHidden": (0..<1023).map { "工具 >>> app.old.\($0)" },
  ])
  #expect(try crowded.collecting([collectRow("app.link")]) == crowded)
}


@Test func barCollectRejectsAmbiguousIdentifierInSingleAndBulkMoves() throws {
  let ambiguous = ">>> app.offline"
  #expect(throws: CocoaError.self) {
    try collectRules.moving(bundle: ambiguous, name: "工具", to: .ordinary)
  }
  #expect(throws: CocoaError.self) {
    try collectRules.collecting([collectRow("app.a"), collectRow(ambiguous)])
  }
  let safe = try collectRules.collecting([collectRow("app.good", "名称 >>> 含分隔符")])
  #expect(safe.section("app.offline") == .always)
  #expect(safe.section("app.good") == .ordinary)
}
