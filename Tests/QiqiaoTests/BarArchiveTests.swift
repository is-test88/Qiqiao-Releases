import Foundation
import Testing

@testable import Qiqiao

private let archiveRules = BarRules([
  "arrOfNormalHidden": ["普通 >>> example.normal"],
  "arrOfForEverHidden": ["保留 >>> example.private"],
  "arrOfAlwaysDisplay": ["保留 >>> example.private", "普通 >>> example.normal"],
])

private func barArchiveBytes(_ fields: [String: Any]) throws -> Data {
  try PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0)
}

@Test func barArchiveRestoresOrderIdentityEmptyGroupsAndNilSelection() throws {
  var library = BarProfiles()
  let empty = try BarProfiles.restore(library.archiveData())
  #expect(empty.profiles.isEmpty && empty.selected == nil)
  let first = library.add(name: "工作 👩‍💻", rules: archiveRules)
  let second = library.add(name: first.name, rules: BarRules())
  #expect(second.name == "工作 👩‍💻 2")
  for id in [first.id, second.id] {
    library.select(id)
    let restored = try BarProfiles.restore(library.archiveData())
    #expect(restored.profiles == library.profiles)
    #expect(restored.selected == library.selected)
  }
  library.remove(second.id)
  let restored = try BarProfiles.restore(library.archiveData())
  #expect(restored.profiles == [first] && restored.selected == nil)
}

@Test func barArchiveChecksVersionBeforeSchema() throws {
  let future = try barArchiveBytes(["version": 2, "new": true])
  #expect(throws: StoreError.incompatible) { try BarProfiles.restore(future) }
  for invalid in [0, -1, "1", true, 1.0, 1.5] as [Any] {
    let bytes = try barArchiveBytes(["version": invalid, "profiles": [], "selected": ""])
    #expect(throws: StoreError.damaged) { try BarProfiles.restore(bytes) }
  }
}

@Test func barArchiveRejectsDuplicateIdentityInvalidRowsAndMissingSelection() throws {
  let id = UUID().uuidString
  let row: [String: Any] = ["id": id, "name": "甲", "rules": Data()]
  func rejected(_ entries: [[String: Any]], _ selection: String = "") throws {
    let data = try barArchiveBytes(["version": 1, "profiles": entries, "selected": selection])
    #expect(throws: (any Error).self) { try BarProfiles.restore(data) }
  }
  try rejected([row], UUID().uuidString)
  try rejected([row, ["id": id, "name": "乙", "rules": Data()]])
  try rejected([row, ["id": UUID().uuidString, "name": "甲", "rules": Data()]])
  for name in ["", "  ", "甲 ", "甲\n乙", "甲\u{2028}乙", String(repeating: "A", count: 1025)] {
    try rejected([["id": id, "name": name, "rules": Data()]])
  }
  let contaminated = try barArchiveBytes([
    "arrOfNormalHidden": ["甲 >>> example.test"], "unrelated": true,
  ])
  for bytes in [Data([1]), Data(count: BarRules.maxBytes + 1), contaminated] {
    try rejected([row, ["id": UUID().uuidString, "name": "乙", "rules": bytes]])
  }
  try rejected([["id": "bad", "name": "甲", "rules": Data()]])
  try rejected([["id": id, "name": "甲"]])
  try rejected([["id": id, "name": "甲", "rules": false]])
  try rejected([["id": id, "name": "甲", "rules": Data(), "extra": true]])
  let extra = try barArchiveBytes(["version": 1, "profiles": [row], "selected": "", "extra": 1])
  #expect(throws: StoreError.damaged) { try BarProfiles.restore(extra) }
}

@Test func barArchiveEnforcesBoundsInBothDirections() throws {
  var library = BarProfiles()
  for index in 1...32 { library.add(name: String(index), rules: archiveRules) }
  let restored = try BarProfiles.restore(library.archiveData())
  #expect(restored.profiles == library.profiles)
  library.add(name: "33", rules: BarRules())
  #expect(throws: StoreError.damaged) { try library.archiveData() }
  let entries: [[String: Any]] = library.profiles.map {
    ["name": $0.name, "id": $0.id.uuidString, "rules": Data()]
  }
  let data = try barArchiveBytes(["version": 1, "profiles": entries, "selected": ""])
  #expect(throws: StoreError.damaged) { try BarProfiles.restore(data) }
  #expect(BarProfiles.archiveLimit == 36 * 1024 * 1024)
  let oversized = Data(count: BarProfiles.archiveLimit + 1)
  #expect(throws: CocoaError(.fileReadTooLarge)) { try BarProfiles.restore(oversized) }
}
