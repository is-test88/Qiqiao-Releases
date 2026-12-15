import AppKit
import Testing

@testable import Qiqiao

private func fileClip(_ parts: [Clip.Part]) -> Clip {
  Clip(
    parts: parts, title: "文件引用", source: "synthetic",
    size: parts.flatMap(\.values).reduce(0) { $0 + $1.count })
}

@Test func fileReferencesRequireNativeLocalURL() async {
  let file = NSPasteboard.PasteboardType.fileURL.rawValue
  let string = NSPasteboard.PasteboardType.string.rawValue
  let link = NSPasteboard.PasteboardType.URL.rawValue
  let text = Data("file:///tmp/sample.txt".utf8)
  let paths = ClipFiles(
    fileClip([[string: text], [string: Data("/tmp/example".utf8)], [link: text]]))
  #expect(paths.entries.isEmpty)
  let invalid = [
    "/tmp/example", "file:relative", "https://example.invalid/file", "file://remote/tmp/demo",
    "file://user@localhost/tmp/demo", "file:///tmp/%00a", "file:///tmp/%2Ftest",
    "file:///tmp/a?b", "file:///tmp/a#b", "file:///tmp/%FF", "file:///tmp/%2e%2e/other",
  ]
  for value in invalid {
    let files = ClipFiles(fileClip([[file: Data(value.utf8), string: text]]))
    #expect(files.entries.count == 1 && files.entries.first?.url == nil)
  }
  let malformed = ClipFiles(fileClip([[file: Data([0xff])]]))
  guard case .unavailable(let reason) = await malformed.selection() else {
    Issue.record("损坏的文件引用不可定位")
    return
  }
  #expect(!reason.isEmpty)
}

@Test @MainActor func nativeFilesPreserveOrderAndDoNotSubstituteNames() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let manager = FileManager.default
  let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  let sub = root.appendingPathComponent("子目录", isDirectory: true)
  try manager.createDirectory(at: sub, withIntermediateDirectories: true)
  defer { try? manager.removeItem(at: root) }
  let first = root.appendingPathComponent("同名 #1%.txt")
  let second = sub.appendingPathComponent(first.lastPathComponent)
  for url in [first, second] { try Data([1]).write(to: url) }
  let ordered = [second, first, sub, second]
  #expect(board.writeObjects(ordered.map { $0 as NSURL }))
  let version = board.changeCount
  let item = try #require(Clip.read(board, source: "synthetic"))
  let files = ClipFiles(item)
  #expect(files.entries.map(\.id) == [0, 1, 2, 3])
  #expect(files.entries[0].label != files.entries[1].label)
  let full = await files.selection()
  #expect(full == .ready(ordered))
  try manager.removeItem(at: first)
  guard case .unavailable(let reason) = await files.selection() else {
    Issue.record("失效的批次不能无提示跳过")
    return
  }
  #expect(reason.contains("第 2 项"))
  guard case .unavailable = await files.selection(only: 1) else {
    Issue.record("不能替换为另一目录下的同名文件")
    return
  }
  let single = await files.selection(only: 3)
  #expect(single == .ready([second]))
  let mixed = ClipFiles(
    fileClip([[NSPasteboard.PasteboardType.string.rawValue: Data("text".utf8)], item.parts[0]]))
  #expect(mixed.entries.map(\.id) == [1])
  let missing = await mixed.selection(only: 0)
  guard case .unavailable = missing else {
    Issue.record("非文件项不得定位")
    return
  }
  #expect(board.changeCount == version)
}
