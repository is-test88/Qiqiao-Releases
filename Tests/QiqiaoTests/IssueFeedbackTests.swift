import Foundation
import Testing
@testable import Qiqiao

@Test func issuePublishesOnlyValidSubmissions() throws {
  var draft = IssueDraft(title:"测试", detail:"说明")
  #expect(!IssueDraft().valid)
  #expect(throws: IssueService.Failure.self) { try IssueService.submissionBody(IssueDraft()) }
  #expect(draft.valid)
  #expect(draft.environment == IssueDraft.system)
  let included = try IssueService.submissionBody(draft)
  let original = try #require(JSONSerialization.jsonObject(with: included) as? [String: Any])
  #expect(original["environment"] as? String == IssueDraft.system)
  draft.environment = nil
  let saved = try JSONEncoder().encode(draft)
  #expect(!String(decoding: saved, as: UTF8.self).contains("publish"))
  let data = try IssueService.submissionBody(draft)
  let request = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  #expect(request["publish"] as? Bool == true)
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

@Test func feedbackAttachmentsRespectLimitsAndRetryChoice() throws {
  var draft = IssueDraft(title: "图片", detail: "测试")
  #expect(draft.images.isEmpty)
  draft.environment = nil
  draft.images = Array(repeating: Data([1]), count: 3)
  let first = try IssueService.submissionBody(draft)
  let decoded = try JSONDecoder().decode(IssueDraft.self, from: first)
  #expect(decoded.environment == nil)
  #expect(decoded.images == draft.images)
  #expect(decoded.id == draft.id)
  draft.images.append(Data([2]))
  #expect(!draft.valid)
  draft.images = [Data(count: FeedbackImage.maxBytes + 1)]
  #expect(!draft.valid)
  #expect(FeedbackImage.jpeg(Data("invalid".utf8)) == nil)
}
