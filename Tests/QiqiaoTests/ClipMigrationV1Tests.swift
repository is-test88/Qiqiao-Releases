import Foundation
import Testing

@testable import Qiqiao

// Independent v1 sample generated with Python plistlib and Node crypto, not our encoder.
// Never regenerate it on format changes. A new writer needs its own new sample.
@Test func clipMigrationV1ReadsIndependentFrozenPackage() throws {
  let base64 = """
    UVFDTElQAAHmeqm7e9MiK9lgq0juCBNihp9SToJvBlNwxsDLrgOGA9DsCFlY5VAe78IbELRumUs3KVU4
    FfMrZPQDA6KaIpbfCo+kfQhOHFM2vC06LwQ8clIqb4ND6ldpPwLHAYcEzGMPrXSczIHKVXPbMpfHVPeB
    jRKoeyNKDT9EOoGKF3N9YHYdeKdxS6Juc2bRzLwd+fmO4u61TzFw1BrU6mPXCUhcVHGjp9eMsofZ1Jl7
    pK8ivdyG9hFr+dxrojlOZmIV1HmKK7FSgKww2FqBL7AwLu/d3VYIRrB3OF/OGmVbBUM+bWuRanPRIYYE
    jJ8nqbEacpQ93O5Esr1yd3msWY7SfIFOzBTstjm5aovpJKVFv11/q7Tn/czQoVE4C+fzxIEKNvnVUAU2
    c2c+KGmr1RQ8zAUe6rMiJHeDB2MPFUxTc3wTxQXD7+J0a72TEhdKw9ScJkoeMdtjHJF4FHJzbWjEJPhW
    MoORfCmySjWob/XQwhXo0rsgRdn9jsSRr3eTd07xl+g+8nT+hcsh15B/QAk4lfDyzbWB5Atfjz2oWeeZ
    aSNl3eh7T9PQCg==
    """
  let data = try #require(Data(base64Encoded: base64, options: .ignoreUnknownCharacters))
  let archive = try ClipArchiveCipher.open(data, password: "fixture-only-七巧")
  let board = try #require(archive.boards.first)
  #expect(board.id.uuidString == "68B747A3-FB49-4009-86E3-A9E603700073")
  #expect(board.name == "跨版本测试" && board.tint == .mint)
  let entry = try #require(archive.entries.first)
  #expect(entry.id.uuidString == "AAFE1BB0-0624-4A59-87F3-6B25F5092305")
  #expect(entry.created == Date(timeIntervalSince1970: 1767225600))
  #expect(entry.plainText == "七巧 · v1" && entry.source == "fixture")
  #expect(entry.pinned && entry.boardID == board.id)
  let plan = try ClipMerge(archive, into: History(), boardID: board.id)
  #expect(plan.added == 1 && plan.newBoards == 1 && plan.expired == 0)
}
