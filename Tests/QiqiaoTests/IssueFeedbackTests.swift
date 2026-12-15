import Foundation
import Testing
@testable import Qiqiao

@Test func issueRequiresConsentAndValidText() throws {
  var draft = IssueDraft(title:"测试", detail:"说明")
  #expect(!draft.valid)
  draft.publish = true
  #expect(draft.valid)
  let data = try JSONEncoder().encode(draft)
  #expect(!String(decoding:data, as:UTF8.self).contains("environment"))
  #expect(try JSONDecoder().decode(IssueDraft.self, from:data).id == draft.id)
  draft.title = "标题\n另一行"
  #expect(!draft.valid)
  draft.title = String(repeating:"🧩", count:41)
  #expect(!draft.valid)
  draft.title = "正常"
  draft.detail = "  \n"
  #expect(!draft.valid)
  draft.detail = String(repeating:"字", count:3001)
  #expect(!draft.valid)
}

@Test func issueRequiresRealReceipt() throws {
  let data = Data(#"{"number":42,"url":"https://example.invalid"}"#.utf8)
  #expect(try IssueService.receipt(200, data).url.absoluteString == "https://github.com/is-test88/Qiqiao-Releases/issues/42")
  for status in [301,400,403,409,413,429,500] {
    #expect(throws: IssueService.Failure.self) { try IssueService.receipt(status,data) }
  }
  for body in ["{}", "invalid", #"{"number":0}"#] {
    #expect(throws: IssueService.Failure.self) { try IssueService.receipt(200,Data(body.utf8)) }
  }
}
