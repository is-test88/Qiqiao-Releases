#if !QIQIAO_STORE
  import Foundation
  import Testing
  @testable import Qiqiao

  @MainActor @Test func cloudRevokeDistinguishesRepeatedSharesOnTheSameService() {
    func row(_ provider: CloudProvider) -> CloudSharing.Row {
      .init(name: "照片.png", provider: provider, result: .init(detail: "分享成功"))
    }
    let first = row(.imgur), other = row(.google), second = row(.imgur)
    let rows = [second, other, first]
    #expect(other.title(in: rows) == other.name)
    #expect(first.title(in: rows) != second.title(in: rows))
    #expect(first.title(in: rows) == first.title(in: [row(.imgur)] + rows))
    #expect(!first.title(in: rows).contains(first.id.uuidString))
  }

  @Test func cloudLinksRejectMismatchedObjectsAndExpiredSignatures() throws {
    let base = "https://demo.s3.us-west-2.amazonaws.com/"
    let query =
      "?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Signature=" + String(repeating: "0", count: 64)
      + "&X-Amz-Date=20260101T000000Z&X-Amz-Expires=600"
    let now = Date(timeIntervalSince1970: 1_767_225_600)
    let (url, expiry) = try CloudRequest.signedURL(base + "test" + query, now: now)
    #expect(expiry.timeIntervalSince(now) == 600)
    for raw in [
      base + "other" + query, base + "test" + query + "&X-Amz-Expires=120",
      "http://demo.s3.us-west-2.amazonaws.com/test" + query, "https://example.org/test" + query,
    ] {
      #expect(throws: CloudRequest.Failure.self) {
        try CloudRequest.signedURL(raw, sameAs: url, now: now)
      }
    }
    #expect(throws: CloudRequest.Failure.self) {
      try CloudRequest.signedURL(base + "test" + query, now: expiry)
    }
  }
#endif
