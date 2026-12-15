import CoreGraphics
import Testing

@testable import Qiqiao

private func window(_ pid: Int32 = 2, _ x: CGFloat = 20, _ title: String = "文稿") -> WindowIdentity {
  WindowIdentity(pid: pid, title: title, frame: CGRect(x: x, y: -460, width: 1300, height: 700))
}
@Test func onlyOneMatchingWindow() {
  let target = window()
  #expect(
    (try? target.previewIndex(in: [window(1), window(2, 500), window(2, 20, "草稿"), window(2, 20.5)], bundle: "")) == 3)
  #expect((try? target.previewIndex(in: [target, target], bundle: "")) == nil)
  #expect((try? target.previewIndex(in: [window(1)], bundle: "")) == nil)
  #expect(!window(2, 20, "").matches(window(2, 20, "")))
}
@Test func previewKeepsAspectRatioAndBounds() {
  #expect(window().previewSize == CGSize(width: 520, height: 280))
  #expect(window().detailSize == CGSize(width: 1440, height: 775))
  let tall = WindowIdentity(
    pid: 2, title: "竖屏", frame: CGRect(x: 0, y: 0, width: 200, height: 2000))
  #expect(tall.previewSize == CGSize(width: 28, height: 280))
  #expect(WindowIdentity(pid: 2, title: "空", frame: .zero).previewSize == nil)
}
@Test @MainActor func previewClearsWithCatalog() async {
  let catalog = Catalog()
  let row = Target(pid: 2, name: "测试", detail: "文稿", appOnly: false)
  catalog.preview.show(row) { throw PreviewError.permission }
  #expect(catalog.preview.target?.id == row.id)
  catalog.clear()
  await Task.yield()
  #expect(catalog.preview.target == nil)
  #expect(catalog.preview.message == nil)
  #expect(catalog.preview.image == nil)
}
@Test @MainActor func hiddenWindowsNeverRequestPreview() {
  let preview = WindowPreview()
  let app = Target(pid: 22, name: "应用", detail: "打开应用", appOnly: true)
  let minimized = Target(pid: 22, name: "应用", detail: "文稿", appOnly: false, minimized: true)
  for row in [app, minimized] {
    preview.show(row) {
      Issue.record("不应读取画面")
      throw PreviewError.changed
    }
    #expect(preview.target == nil)
  }
}

@Test func surfaceIdentityRejectsReplacementAndMovement() throws {
  let bounds = CGRect(x: -600, y: 60, width: 320, height: 280)
  let surface = WindowSurface(number: 12, pid: 7, bounds: bounds)
  let other = WindowSurface(number: 13, pid: 7, bounds: bounds)
  try surface.validate([other, surface])
  for invalid in [
    [], [other], [surface, surface], [WindowSurface(number: 12, pid: 8, bounds: bounds)],
    [WindowSurface(number: 12, pid: 7, bounds: bounds.offsetBy(dx: 1, dy: 0))],
  ] {
    #expect(throws: PreviewError.changed) { try surface.validate(invalid) }
  }
}

@Test @MainActor func applicationPreviewIsBoundToSelectedPage() async {
  let preview = WindowPreview()
  let surfaces = [7, 7, 8].enumerated().map { index, pid in
    WindowSurface(
      number: CGWindowID(index + 1), pid: pid_t(pid),
      bounds: CGRect(x: 0, y: 0, width: 60, height: 60))
  }
  let row = Target(pid: 7, name: "文稿", detail: "多个窗口", appOnly: true, surfaces: surfaces)
  for page in [-1, 2, 3] {
    preview.show(row, page: page) {
      Issue.record("越界或不属于此应用")
      throw PreviewError.changed
    }
    #expect(preview.target == nil)
  }
  preview.show(row, page: 0) {
    try? await Task.sleep(for: .milliseconds(50))
    throw PreviewError.changed
  }
  await Task.yield()
  preview.show(row, page: 1) { throw PreviewError.permission }
  for _ in 0..<100 where preview.message == nil { try? await Task.sleep(for: .milliseconds(2)) }
  #expect(preview.page == 1)
  #expect(preview.message == PreviewError.permission.rawValue)
  try? await Task.sleep(for: .milliseconds(65))
  #expect(preview.message == PreviewError.permission.rawValue)
  preview.clear()
  #expect(preview.target == nil && preview.page == 0 && preview.message == nil)
}

@Test func chromePreviewMatchesOnlyOneVerifiedSurface() throws {
  let bundle = "com.google.Chrome"
  let ax = window(2, 20, "文稿 - Google Chrome")
  #expect(try ax.previewIndex(in: [window()], bundle: bundle) == 0)
  #expect(try ax.previewIndex(in: [ax], bundle: bundle) == 0)
  #expect(throws: PreviewError.ambiguous) {
    try ax.previewIndex(in: [ax, window()], bundle: bundle)
  }
  #expect(throws: PreviewError.changed) {
    try ax.previewIndex(in: [window(3), window(2, 30), window(2, 20, "草稿")], bundle: bundle)
  }
  #expect(!ax.matches(window(), bundle: "org.example"))
  #expect(!window(2, 20, " - Google Chrome").matches(window(2, 20, ""), bundle: bundle))
}

@Test @MainActor func previewRecoversTransientMismatchOnce() async throws {
  let preview = WindowPreview()
  let target = Target(pid: 2, name: "示例", detail: "文稿", appOnly: false)
  actor Source {
    var attempts = 0
    func load() throws -> CGImage {
      attempts += 1
      if attempts == 1 { throw PreviewError.changed }
      let context = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      return try #require(context?.makeImage())
    }
  }
  let source = Source()
  preview.show(target) { try await source.load() }
  for _ in 0..<100 where preview.image == nil { try await Task.sleep(for: .milliseconds(10)) }
  #expect(await source.attempts == 2)
  #expect(preview.target?.id == target.id && preview.image != nil && preview.failure == nil)
}
