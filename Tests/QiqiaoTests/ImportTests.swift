import Foundation
import Testing

@testable import Qiqiao

@Test func importBoundaries() throws {
  func encode(_ x: [String: Any]) throws -> Data {
    try PropertyListSerialization.data(fromPropertyList: x, format: .binary, options: 0)
  }
  let data = try encode([
    "arrOfNormalHidden": ["A >>> a", "A >>> a", "B >>> b"], "arrOfForEverHidden": ["B >>> b"],
    "other": "ignored",
  ])
  let rules = try BarRules.decode(data)
  #expect(rules.normal == ["a"])
  #expect(rules.hidden == ["b"])
  for bad in [
    try encode(["unrelated": true]), try encode(["arrOfNormalHidden": ["unrelated"]]),
    Data(count: BarRules.maxBytes + 1),
  ] {
    #expect(throws: (any Error).self) { try BarRules.decode(bad) }
  }
}
