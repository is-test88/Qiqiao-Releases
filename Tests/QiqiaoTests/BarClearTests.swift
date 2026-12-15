import Foundation
import Testing

@testable import Qiqiao

private let clearRules = BarRules([
  "arrOfNormalHidden": ["普通 >>> example.normal"],
  "arrOfForEverHidden": ["私密 >>> example.private"],
  "arrOfAlwaysDisplay": ["置前 >>> example.first", "私密 >>> example.private"],
])

private func withClearBackup(_ test: (inout BarLibrary, URL) throws -> Void) throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: folder) }
  var library = BarLibrary()
  library.change {
    $0.add(name: "其他方案", rules: BarRules(["arrOfAlwaysDisplay": ["其他 >>> example.other"]]))
    $0.add(name: "清空目标", rules: clearRules)
  }
  try test(&library, folder.appendingPathComponent("分组备份.plist"))
}

@Test func barClearBacksUpOnlySelectedAndSupportsUndo() throws {
  try withClearBackup { library, file in
    let prior = library.layouts
    let request = try #require(library.pendingClear)
    let result = try library.clear(request, backup: file)
    #expect(result)
    #expect(library.layouts.profiles.count == 2)
    #expect(library.layouts.profiles.first == prior.profiles.first)
    #expect(library.layouts.selected?.id == request.profile.id)
    #expect(library.layouts.selected?.name == request.profile.name)
    #expect(library.layouts.selected?.rules == BarRules())
    #expect(library.pendingClear == nil)
    var restored = BarLibrary()
    try restored.load([file])
    #expect(restored.layouts.selected?.rules == clearRules)
    library.undo()
    #expect(library.layouts.profiles == prior.profiles)
    #expect(library.layouts.selected == request.profile)
    #expect(library.pendingClear != request)
    #expect(try BarRules.decode(Data(contentsOf: file)) == clearRules)
  }
}

@Test func barClearCancellationAndStaleConfirmationNeverWrite() throws {
  try withClearBackup { library, file in
    let request = try #require(library.pendingClear)
    let cancelled = try library.clear(request, backup: nil)
    #expect(!cancelled)
    #expect(library.pendingClear == request)
    let other = try #require(library.layouts.profiles.first)
    library.change { _ = $0.select(other.id) }
    #expect(throws: BarLibrary.ClearError.stale) { try library.clear(request, backup: file) }
    library.undo()
    #expect(library.layouts.selected == request.profile)
    #expect(throws: BarLibrary.ClearError.stale) { try library.clear(request, backup: file) }
    let updated = try #require(library.pendingClear)
    library.change { _ = $0.replaceSelected(with: other.rules) }
    #expect(throws: BarLibrary.ClearError.stale) { try library.clear(updated, backup: file) }
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }
}

@Test func barClearRejectsExistingAndUnwritableTargetsWithoutChangingHistory() throws {
  try withClearBackup { library, file in
    let request = try #require(library.pendingClear)
    let bytes = Data("keep".utf8)
    try bytes.write(to: file)
    let root = file.deletingLastPathComponent()
    let link = root.appendingPathComponent("link.plist")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    for target in [file, root, link, root.appendingPathComponent("missing/file.plist")] {
      #expect(throws: (any Error).self) { try library.clear(request, backup: target) }
      #expect(library.pendingClear == request)
    }
    #expect(try Data(contentsOf: file) == bytes)
    library.undo()
    #expect(library.layouts.profiles.isEmpty && !library.canUndo)
  }
}
