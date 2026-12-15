import Foundation
import Testing

@testable import Qiqiao

@MainActor @Test func folderWatchDoesNotReviveOnPageReopen() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let model = Model()
  let page = model.deck.selected
  let watch = model.folderWatch
  defer { watch.stop() }
  for keyword in ["Draft", " draft "] {
    watch.start(folder: root, page: page, filter: .all, keyword: keyword, model: model)
  }
  try #require(watch.rows.count == 1)
  let id = try #require(watch.rows.first?.id)
  watch.suspend()
  #expect(watch.rows.first?.paused == true)
  watch.toggle(id, model: model)
  let deadline = ContinuousClock.now.advanced(by: .seconds(6))
  while watch.rows.first?.ready != true && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(25))
  }
  try #require(watch.rows.first?.ready == true)
  try Data([1]).write(to: root.appending(path: "Draft.pdf"))
  try model.deck.close()
  #expect(watch.rows.isEmpty)
  try model.deck.reopen()
  #expect(model.deck.selected == page)
  try await Task.sleep(for: .seconds(1))
  #expect(watch.rows.isEmpty)
  #expect(model.shelf.urls.isEmpty)
}

@MainActor @Test func folderWatchRefusesReplacementAfterPause() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let folder = root.appending(path: "Inbox")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let model = Model()
  let watch = model.folderWatch
  defer { watch.stop() }
  watch.start(folder: folder, page: model.deck.selected, filter: .pdf, keyword: "", model: model)
  let id = try #require(watch.rows.first?.id)
  watch.suspend()
  try FileManager.default.moveItem(at: folder, to: root.appending(path: "Original"))
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  watch.toggle(id, model: model)
  let deadline = ContinuousClock.now.advanced(by: .seconds(4))
  while watch.rows.first?.paused != true && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(25))
  }
  #expect(watch.rows.first?.paused == true)
  #expect(watch.rows.first?.ready == false)
  #expect(watch.rows.first?.status.contains("重选") == true)
}
