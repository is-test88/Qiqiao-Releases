import CoreGraphics
import Foundation
import ScreenCaptureKit
import Testing

@testable import Qiqiao

@Test func previewCaptureFailureDoesNotSuggestRepeatedAuthorization() {
  let capture = PreviewError.classify(NSError(domain: SCStreamErrorDomain, code: -3811))
  #expect(capture == .captureFailed)
  #expect(capture.canRetry && capture.rawValue.contains("-3811"))
  #expect(!capture.rawValue.contains("权限"))
  #expect(PreviewError.classify(NSError(domain: "other", code: -3811)) == .unavailable)
  #expect(PreviewError.classify(NSError(domain: SCStreamErrorDomain, code: -3801)) == .permission)
  #expect(PreviewError.classify(NSError(domain: SCStreamErrorDomain, code: -3803)) == .unsupported)
  for code in [-3813, -3814, -3815] {
    #expect(PreviewError.classify(NSError(domain: SCStreamErrorDomain, code: code)) == .changed)
  }
  #expect(PreviewError.classify(PreviewError.ambiguous) == .ambiguous)
  #expect(!PreviewError.changed.canRetry && !PreviewError.ambiguous.canRetry)
}

@Test func failedWindowPreviewOffersOnlyTheSameApplication() {
  let row = Target(pid: 7, name: "应用", detail: "文稿", appOnly: false, bundle: "test.example", launched: Date())
  for failure: PreviewError in [
    .changed, .ambiguous, .permission, .displayPaused, .captureFailed, .unavailable, .unsupported,
  ] {
    let request = PreviewOpenRequest(row, failure: failure)
    let target = request.target
    #expect(request.application && target.id == row.id && target.launched == row.launched)
    #expect(target.pid == row.pid && target.bundle == row.bundle)
  }
  #expect(!PreviewOpenRequest(row, failure: nil).application)
  let app = Target(pid: 7, name: "应用", detail: "", appOnly: true)
  #expect(PreviewOpenRequest(app, failure: nil).application)
  #expect(PreviewOpenRequest(app, failure: .changed).target.id == app.id)
}

@Test @MainActor func previewRetryStaysOnSelectedPageAndClearsFailure() async {
  let preview = WindowPreview()
  let surfaces = [1, 2].map {
    WindowSurface(
      number: CGWindowID($0), pid: 7,
      bounds: CGRect(x: 0, y: 0, width: 90, height: 60))
  }
  let row = Target(pid: 7, name: "示例", detail: "", appOnly: true, surfaces: surfaces)
  preview.show(row, page: 1) { throw NSError(domain: SCStreamErrorDomain, code: -3811) }
  for _ in 0..<100 where preview.failure == nil { try? await Task.sleep(for: .milliseconds(2)) }
  #expect(preview.failure == .captureFailed && preview.page == 1 && preview.image == nil)
  preview.show(row, page: preview.page) {
    let context = CGContext(
      data: nil, width: 3, height: 2, bitsPerComponent: 8, bytesPerRow: 12,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    return try #require(context?.makeImage())
  }
  #expect(preview.failure == nil)
  for _ in 0..<100 where preview.image == nil { try? await Task.sleep(for: .milliseconds(2)) }
  #expect(preview.target?.id == row.id && preview.page == 1)
  #expect(preview.image?.width == 3 && preview.message == nil)
  preview.clear()
  #expect(preview.image == nil && preview.failure == nil && preview.target == nil)
}

@Test func previewWaitsForAwakeDisplayWithoutAssumingPermissionDenial() {
  #expect(!PreviewDisplays.paused([]))
  #expect(PreviewDisplays.paused([(false, true), (true, true)]))
  #expect(!PreviewDisplays.paused([(false, true), (true, false)]))
  #expect(PreviewError.displayPaused.canRetry)
  #expect(!PreviewError.displayPaused.rawValue.contains("权限"))
}

@MainActor @Test func previewFallbackPassesMembershipButStillRejectsRetiredRows() {
  // Use a nonexistent process. A current row must reach process validation,
  // and a retired row must fail before activation or any AX action.
  let model = Model()
  var hidden = false
  model.hide = { hidden = true }
  let row = Target(pid: -1, name: "示例", detail: "示例窗口", appOnly: false, launched: Date())
  let request = PreviewOpenRequest(row, failure: .changed)
  model.catalog.rows = [row]
  model.catalog.open(request.target, bar: false, model: model, application: request.application)
  #expect(!hidden && model.note == "应用已退出，请刷新")
  model.catalog.rows = [Target(pid: -1, name: row.name, detail: row.detail, appOnly: false)]
  model.catalog.open(request.target, bar: false, model: model, application: request.application)
  #expect(!hidden && model.note == "列表已更新，请重新选择")
  model.catalog.clear()
}
