import AppKit
import Testing

@testable import Qiqiao

@MainActor private func withIntentModel(_ test: @MainActor (Model) async throws -> Void) async throws {
  let suite = "local.qiqiao.shelf.intent." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let model = Model(clipDefaults: defaults, menuDefaults: defaults)
  try await test(model)
}

@MainActor private func expectIntentRejection(
  _ request: ShelfIntentRequest, model: Model, sensitive: String, cancelled: Bool = false
) async {
  let before = model.deck.snapshot
  let pages = model.deck.pages.map(\.id)
  let selected = model.deck.selected
  let tab = model.tab
  let query = model.query
  let task = Task { @MainActor in
    try await model.performShelfIntent(request)
  }
  // The child cannot start on this actor until the first suspension point.
  if cancelled { task.cancel() }
  do {
    try await task.value
    Issue.record("意外接受了不可执行的暂存架请求")
  } catch {
    #expect(!error.localizedDescription.contains(sensitive))
  }
  let after = model.deck.snapshot
  #expect(model.deck.pages.map(\.id) == pages && model.deck.selected == selected)
  #expect(after.layout == before.layout && after.fileRevision == before.fileRevision)
  #expect(after.files == before.files && after.missing == before.missing)
  #expect(after.accesses.count == before.accesses.count)
  for (url, old) in before.accesses { #expect(after.accesses[url] === old) }
  #expect(model.tab == tab && model.query == query)
  #expect(!model.note.contains(sensitive))
  #expect(model.contentTask == nil)
}

@MainActor @Test func shelfIntentCreatesAndOpensNamedPagesWithoutReplacingContents() async throws {
  try await withIntentModel { model in
    let original = model.deck.selected
    let text = "仅存入目标架的原文 🍊\n第二行"
    try await model.performShelfIntent(.text(text, .current))
    let first = try #require(model.shelf.urls.first)
    let retained = try #require(model.shelf.accesses[first])
    #expect(retained.content == .text(text))
    #expect(!model.note.contains(text))

    try await model.performShelfIntent(.create("Project A"))
    #expect(model.deck.pages.count == 2)
    let work = try #require(model.deck.pages.first { $0.name == "Project A" })
    try await model.performShelfIntent(.open(.named("  pROJECT a  ")))
    #expect(model.deck.selected == work.id && model.shelf.urls.isEmpty)
    try await model.performShelfIntent(.open(.current))
    #expect(model.deck.selected == work.id && model.deck.pages.count == 2)
    try model.deck.select(original)
    let link = try #require(URL(string: "https://example.org/path?token=synthetic-private#part"))
    try await model.performShelfIntent(.link(link, .named(" project A ")))
    let target = try #require(model.deck.pages.first { $0.id == work.id })
    #expect(target.shelf.nativeContents(target.shelf.urls) == [.link(link)])
    #expect(!model.note.contains("synthetic-private"))
    let old = try #require(model.deck.pages.first { $0.id == original })
    #expect(old.shelf.urls == [first] && old.shelf.accesses[first] === retained)
    #expect(try Data(contentsOf: first) == Data(text.utf8))
    #expect(model.deck.pages.count == 2 && model.history.entries.isEmpty)
  }
}

@MainActor @Test func shelfIntentImageCreatesOnlyOneNewPageWithDecodablePNG() async throws {
  try await withIntentModel { model in
    let original = model.deck.selected
    let image = try #require(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 3, pixelsHigh: 1, bitsPerSample: 8,
      samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0))
    for x in 0..<3 { image.setColor(.blue, atX: x, y: 0) }
    let data = try #require(image.representation(using: .png, properties: [:]))
    try await model.performShelfIntent(.image(data, .new))
    #expect(model.deck.pages.count == 2)
    #expect(model.deck.pages.first { $0.id == original }?.shelf.urls.isEmpty == true)
    let page = try #require(model.deck.pages.first { $0.id != original })
    let contents = try #require(page.shelf.nativeContents(page.shelf.urls))
    try #require(contents.count == 1)
    guard case .png(let bytes) = contents[0] else {
      Issue.record("没有收到图片")
      return
    }
    let decoded = try #require(NSBitmapImageRep(data: bytes))
    #expect(decoded.pixelsWide == 3 && decoded.pixelsHigh == 1)
    try await model.performShelfIntent(.create(nil))
    #expect(model.deck.pages.count == 3)
    #expect(Set(model.deck.pages.map { $0.name.lowercased() }).count == 3)
  }
}

@MainActor @Test func shelfIntentRejectsUnknownNamesDuplicatesAndUnsafeContentAtomically() async throws {
  try await withIntentModel { model in
    try await model.performShelfIntent(.text("原件", .current))
    try model.deck.create()
    try model.deck.edit(name: "Project", pinned: true, list: true, color: 2)
    model.tab = .paste
    model.query = "正在搜索"
    let secret = "synthetic-private"
    let credential = try #require(URL(string: "https://user:\(secret)@example.org/"))
    let local = URL(fileURLWithPath: "/fixture/" + secret)
    let other = try #require(URL(string: "ftp://example.org/" + secret))
    let requests: [ShelfIntentRequest] = [
      .open(.named(secret)), .text(secret, .named("  " + secret + "  ")),
      .create("pRoJeCt"), .create(String(repeating: "长", count: 33)),
      .link(credential, .new), .link(local, .current), .link(other, .named("Project")),
      .text("", .new), .text(String(repeating: "x", count: ShelfContent.textLimit + 1), .new),
      .image(Data(secret.utf8), .new),
    ]
    for request in requests {
      await expectIntentRejection(request, model: model, sensitive: secret)
    }
    #expect(model.history.entries.isEmpty)
  }
}

@MainActor @Test func shelfIntentBusyAndCancellationLeaveNoPageAndPermitRetry() async throws {
  try await withIntentModel { model in
    let text = "被取消的内容"
    model.busy = true
    await expectIntentRejection(.text(text, .new), model: model, sensitive: text)
    model.busy = false
    await expectIntentRejection(.text(text, .new), model: model, sensitive: text, cancelled: true)
    await expectIntentRejection(.create(text), model: model, sensitive: text, cancelled: true)
    try await model.performShelfIntent(.text("重试", .new))
    #expect(model.deck.pages.count == 2)
    let items = model.deck.pages.flatMap { $0.shelf.nativeContents($0.shelf.urls) ?? [] }
    #expect(items == [.text("重试")])
  }
}

@MainActor @Test func shelfIntentPageLimitDoesNotBlockAnExistingNamedDestination() async throws {
  try await withIntentModel { model in
    try model.deck.edit(name: "Work", pinned: false, list: nil, color: 0)
    for _ in 1..<ShelfDeck.maxPages { try model.deck.create() }
    await expectIntentRejection(.text("超限", .new), model: model, sensitive: "超限")
    try await model.performShelfIntent(.text("现有架", .named(" work ")))
    let target = try #require(model.deck.pages.first { $0.name == "Work" })
    #expect(target.shelf.nativeContents(target.shelf.urls) == [.text("现有架")])
    #expect(model.deck.pages.count == ShelfDeck.maxPages)
  }
}

@MainActor @Test func shelfIntentRejectsCurrentPageSwitchDuringFileRead() async throws {
  try await withIntentModel { model in
    let other = model.deck.selected
    try model.deck.create()
    let origin = model.deck.selected
    var expected = model.deck
    try expected.select(other)
    let request = ShelfIntentRequest.loadFiles(.current) {
      try await MainActor.run {
        #expect(model.contentPage == origin)
        #expect(model.contentTask != nil)
        try model.deck.select(other)
      }
      return [ShelfIntentFile(name: "sample.txt", data: Data("fixture".utf8))]
    }
    do {
      try await model.performShelfIntent(request)
      Issue.record("读取期间发生切架，仍然提交了文件")
    } catch ShelfIntentFailure.changed {}
    #expect(model.deck.selected == other)
    #expect(model.deck.snapshot.layout == expected.snapshot.layout)
    #expect(model.deck.fileRevision == expected.fileRevision)
    #expect(model.deck.snapshot.files.isEmpty && model.deck.snapshot.accesses.isEmpty)
    #expect(model.contentTask == nil && model.contentPage == nil)
  }
}

@MainActor private final class IntentAdmission {
  var allowed = true
}

@MainActor @Test func shelfIntentRechecksAdmissionAfterFileReadBeforeCreatingPage() async throws {
  try await withIntentModel { model in
    let admission = IntentAdmission()
    let original = model.deck.selected
    let revision = model.deck.fileRevision
    let request = ShelfIntentRequest.loadFiles(.new) {
      await MainActor.run { admission.allowed = false }
      return [ShelfIntentFile(name: "sample.txt", data: Data("fixture".utf8))]
    }
    do {
      try await model.performShelfIntent(request, allowed: { admission.allowed })
      Issue.record("读取期间停止接收，仍然新建了暂存架")
    } catch ShelfIntentFailure.busy {}
    #expect(!admission.allowed)
    #expect(model.deck.pages.map(\.id) == [original])
    #expect(model.deck.selected == original && model.deck.fileRevision == revision)
    #expect(model.shelf.urls.isEmpty && model.shelf.accesses.isEmpty)
    #expect(model.contentTask == nil && model.contentPage == nil)
  }
}
