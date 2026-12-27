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
  #expect(try IssueService.receipt(200, data).number == 42)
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

@MainActor @Test func feedbackPickerCannotAttachToAnotherDraftOrOverfillIt() async {
  let composer = IssueComposer()
  let previous = composer.draft.id
  composer.draft = IssueDraft(title: "新反馈", detail: "原始内容", environment: nil)
  await composer.attach(to: previous, count: 1) { [Data([99])] }
  #expect(composer.draft.images.isEmpty)
  let id = composer.draft.id
  await composer.attach(to: id, count: 2) { [Data([1]), Data([2])] }
  let before = composer.draft
  await composer.attach(to: id, count: 0) { [] }
  #expect(composer.draft == before && composer.error == nil)
  await composer.attach(to: id, count: 2) { [Data([3]), Data([4])] }
  #expect(composer.draft == before && composer.error != nil)
  await composer.attach(to: id, count: 1) { [Data([3])] }
  #expect(composer.draft.images == [Data([1]), Data([2]), Data([3])])
  #expect(composer.error == nil && !composer.canAddImages && !composer.loadingImages)
  #expect(composer.draft.environment == nil && composer.draft.id == id)
}

@MainActor @Test func feedbackDecodeDiscardsLateResultAfterDraftReplacement() async {
  let composer = IssueComposer()
  let started = AsyncStream<Void>.makeStream()
  let finish = DispatchSemaphore(value: 0)
  let id = composer.draft.id
  let work = Task {
    defer { started.continuation.finish() }
    await composer.attach(to: id, count: 1) {
      started.continuation.yield()
      _ = finish.wait(timeout: .now() + 3)
      return [Data([1])]
    }
  }
  for await _ in started.stream {
    #expect(!composer.canAddImages)
    composer.draft = IssueDraft()
    finish.signal()
  }
  await work.value
  #expect(composer.draft.id != id && !composer.draft.hasContent && !composer.loadingImages)
}
