import AppIntents
import Foundation
import Testing
@testable import Qiqiao

@Test func shelfIntentReadsRegularFilesAndRejectsInvalidSources() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("sample.bin")
  let bytes = Data([7, 0, 3])
  try bytes.write(to: file)
  let alias = folder.appendingPathComponent("alias")
  try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
  let incoming = try await ShelfIntentInput.files([
    IntentFile(fileURL: file), IntentFile(data: Data(), filename: "empty.dat")])
  #expect(incoming.map(\.data) == [bytes, Data()])
  #expect(incoming.map(\.name) == ["sample.bin", "empty.dat"])
  for source in [alias, folder, folder.appendingPathComponent("missing")] {
    await #expect(throws: Error.self) {
      _ = try await ShelfIntentInput.files([IntentFile(fileURL: source)])
    }
  }
  #expect(try Data(contentsOf: file) == bytes)
}

@MainActor @Test func shelfIntentCopyFailureOrPresentationChangeIsAtomic() async throws {
  let domain = UUID().uuidString
  let preferences = try #require(UserDefaults(suiteName: domain))
  defer { preferences.removePersistentDomain(forName: domain) }
  let model = Model(clipDefaults: preferences, menuDefaults: preferences)
  let original = model.deck.selected
  let first = ShelfIntentFile(name: "同名.txt", data: Data([1]))
  for name in ["../不应写入", "a/b", "", ".hidden", "x:y", "a\u{0}b"] {
    await #expect(throws: Error.self) {
      try await model.performShelfIntent(.files([first, .init(name: name, data: Data([2]))], .new))
    }
    #expect(model.deck.selected == original && model.deck.pages.count == 1)
    #expect(model.shelf.urls.isEmpty && model.contentTask == nil)
  }
  var checks = 0
  do {
    try await model.performShelfIntent(.files([first], .new)) {
      checks += 1
      return checks == 1
    }
    Issue.record("提交前状态改变仍然写入")
  } catch ShelfIntentFailure.busy {}
  #expect(checks == 2 && model.deck.selected == original && model.deck.pages.count == 1)
  try await model.performShelfIntent(.files([first, first], .new))
  #expect(Set(model.shelf.urls).count == 2)
  #expect(model.shelf.urls.allSatisfy { $0.lastPathComponent == first.name })
}
