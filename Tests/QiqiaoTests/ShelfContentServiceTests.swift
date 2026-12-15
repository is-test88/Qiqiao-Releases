import AppKit
import Testing

@testable import Qiqiao

@MainActor @Test func shelfContentServicesAdvertiseOnlySupportedContent() throws {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  let plist = try Data(contentsOf: root.appendingPathComponent("Store/Info.plist"))
  let info = try #require(
    PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any])
  let services = try #require(info["NSServices"] as? [[String: Any]])
  let expected = [
    "将所选内容加入七巧暂存架": #selector(Host.addContentToShelf(_:userData:error:)),
    "用所选内容新建七巧暂存架": #selector(Host.newShelfWithContent(_:userData:error:)),
  ]
  let types: Set<String> = [
    "public.utf8-plain-text", "public.url", "public.png", "public.tiff", "public.jpeg",
  ]
  #expect(Set(ShelfContentBoard.serviceTypes.map(\.rawValue)) == types)
  for (name, selector) in expected {
    let matches = services.filter { ($0["NSMenuItem"] as? [String: String])?["default"] == name }
    try #require(matches.count == 1)
    let service = try #require(matches.first)
    let message = try #require(service["NSMessage"] as? String)
    #expect(NSStringFromSelector(selector) == message + ":userData:error:")
    #expect(service["NSPortName"] as? String == "七巧")
    let sent = try #require(service["NSSendTypes"] as? [String])
    #expect(Set(sent) == types && sent.count == types.count)
  }
}

@MainActor @Test func shelfContentServiceSnapshotsSelectionBeforeReturning() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model()
  try model.deck.create()
  let selected = model.deck.selected
  let text = "保留原文 🍊\n第二行"
  board.clearContents()
  try #require(board.setString(text, forType: .string))
  let version = board.changeCount
  try #require(model.receiveServiceContent(board, service: .current) == nil)
  #expect(board.changeCount == version)
  let task = try #require(model.contentTask)
  board.clearContents()
  try #require(board.setString("不能覆盖", forType: .string))
  #expect(model.receiveServiceContent(board, service: .new) != nil)
  await task.value
  #expect(model.contentTask == nil && model.deck.pages.count == 2)
  #expect(model.deck.selected == selected && model.deck.pages.first?.shelf.urls.isEmpty == true)
  #expect(model.shelf.nativeContents(model.shelf.urls) == [.text(text)])
  #expect(board.string(forType: .string) == "不能覆盖")

  let link = try #require(URL(string: "https://example.org/page?q=1#part"))
  board.clearContents()
  try #require(board.setString(link.absoluteString, forType: .URL))
  let before = Set(model.deck.pages.map(\.id))
  try #require(model.receiveServiceContent(board, service: .new) == nil)
  board.clearContents()
  let cleared = board.changeCount
  await model.contentTask?.value
  #expect(board.changeCount == cleared)
  #expect(model.deck.pages.count == 3)
  let page = try #require(model.deck.pages.first { !before.contains($0.id) })
  #expect(page.shelf.nativeContents(page.shelf.urls) == [.link(link)])
  let original = try #require(model.deck.pages.first { $0.id == selected })
  #expect(original.shelf.nativeContents(original.shelf.urls) == [.text(text)])
}

@MainActor @Test func shelfContentServiceAcceptsAdvertisedImagesOnPrivateBoard() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let bitmap = try #require(NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 1, bitsPerSample: 8,
    samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0))
  bitmap.setColor(.red, atX: 0, y: 0)
  bitmap.setColor(.blue, atX: 1, y: 0)
  let formats: [(NSPasteboard.PasteboardType, NSBitmapImageRep.FileType)] = [
    (.png, .png), (.tiff, .tiff), (.init("public.jpeg"), .jpeg),
  ]
  for (type, format) in formats {
    let model = Model()
    let bytes = try #require(bitmap.representation(using: format, properties: [:]))
    board.clearContents()
    try #require(board.setData(bytes, forType: type))
    try #require(model.receiveServiceContent(board, service: .current) == nil)
    board.clearContents()
    await model.contentTask?.value
    let items = try #require(model.shelf.nativeContents(model.shelf.urls))
    try #require(items.count == 1)
    guard case .png(let data) = items[0] else {
      Issue.record("图片没有以 PNG 存入暂存架")
      continue
    }
    let image = try #require(NSBitmapImageRep(data: data))
    #expect(image.pixelsWide == 2 && image.pixelsHigh == 1)
  }
}

@MainActor @Test func shelfContentServiceRejectsBusyProtectedAndFileOffers() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model()
  let origin = model.deck.selected
  func reject(_ reason: ShelfIntakeError? = nil) {
    let version = board.changeCount
    for service in [ShelfService.current, .new] {
      let error = model.receiveServiceContent(board, service: service)
      #expect(error?.isEmpty == false)
      if let reason { #expect(error == reason.rawValue) }
      #expect(model.contentTask == nil && board.changeCount == version)
      #expect(model.deck.pages.count == 1 && model.deck.selected == origin)
      #expect(model.shelf.urls.isEmpty)
    }
  }
  board.clearContents()
  try #require(board.setString("等待中", forType: .string))
  model.busy = true
  reject(.busy)
  model.busy = false
  let secret = NSPasteboardItem()
  try #require(secret.setString("受保护内容", forType: .string))
  try #require(secret.setString("1", forType: .init("org.nspasteboard.ConcealedType")))
  board.clearContents()
  try #require(board.writeObjects([secret]))
  reject(.protected)

  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let bytes = Data("测试文件".utf8)
  try bytes.write(to: file, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: file) }
  for mixed in [false, true] {
    let item = NSPasteboardItem()
    try #require(item.setString(file.absoluteString, forType: .fileURL))
    if mixed { try #require(item.setString("备用文本", forType: .string)) }
    board.clearContents()
    try #require(board.writeObjects([item]))
    reject()
  }
  #expect(try Data(contentsOf: file) == bytes)
}

@MainActor @Test func shelfContentServiceDecodeFailureDoesNotCreateEmptyPage() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model()
  let initial = model.deck.selected
  let revision = model.deck.fileRevision
  let good = NSPasteboardItem()
  let bad = NSPasteboardItem()
  try #require(good.setString("不可部分加入", forType: .string))
  try #require(bad.setData(Data([0, 1, 2, 3]), forType: .png))
  board.clearContents()
  try #require(board.writeObjects([good, bad]))
  try #require(model.receiveServiceContent(board, service: .new) == nil)
  let task = try #require(model.contentTask)
  await task.value
  #expect(model.contentTask == nil && model.deck.fileRevision == revision)
  #expect(model.deck.pages.count == 1 && model.deck.selected == initial)
  #expect(model.shelf.urls.isEmpty && model.shelf.accesses.isEmpty)
}

@MainActor @Test func shelfContentServiceRejectsPromisesAndFullDeckBeforeSwitching() throws {
  let model = Model()
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let originalTab = model.tab
  let item = NSPasteboardItem()
  try #require(item.setString("备用文字", forType: .string))
  try #require(item.setString("file:///placeholder", forType: .init("com.apple.pasteboard.promised-file-url")))
  try #require(board.writeObjects([item]))
  #expect(model.receiveServiceContent(board, service: .current) != nil)
  board.clearContents()
  try #require(board.setString("架已满", forType: .string))
  for _ in 1..<ShelfDeck.maxPages { try model.deck.create() }
  let origin = model.deck.selected
  #expect(model.receiveServiceContent(board, service: .new) == ShelfDeck.Failure.limit.rawValue)
  #expect(model.contentTask == nil && model.tab == originalTab)
  #expect(model.deck.selected == origin && model.deck.pages.allSatisfy { $0.shelf.urls.isEmpty })
}

@MainActor @Test func shelfContentServiceRejectsMalformedBatchWithoutSavingFallbackText() async throws {
  let model = Model()
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let origin = model.deck.selected
  for address in ["file:///tmp/example", "javascript:void(0)", "https://u:p@example.org", "https://"] {
    let valid = NSPasteboardItem()
    let invalid = NSPasteboardItem()
    try #require(valid.setString("第一项", forType: .string))
    try #require(invalid.setString(address, forType: .URL))
    try #require(invalid.setString("备用文字", forType: .string))
    board.clearContents()
    try #require(board.writeObjects([valid, invalid]))
    if model.receiveServiceContent(board, service: .new) == nil {
      await model.contentTask?.value
    }
    #expect(model.contentTask == nil && model.deck.pages.count == 1)
    #expect(model.deck.selected == origin && model.shelf.urls.isEmpty)
  }
}
