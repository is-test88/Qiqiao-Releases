import Foundation
import Testing

@testable import Qiqiao

private func withQuickFolder(_ body: (URL) async throws -> Void) async throws {
  let fm = FileManager.default
  let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try fm.createDirectory(at: dir, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: dir) }
  try await body(dir)
}

@Test func quickImageConcurrentCollisionsKeepEveryPayload() async throws {
  try await withQuickFolder { dir in
    let stem = "截图 #01 %2F"
    let names = try await withThrowingTaskGroup(of: String.self) { group in
      for i in 1...12 {
        group.addTask {
          let data = Data(repeating: UInt8(i), count: (1 << 20) + 17).dropFirst(2)
          let url = try await QuickImageWriter.write(data, in: dir, stem: stem, suffix: "png")
          #expect(try Data(contentsOf: url) == data)
          return url.lastPathComponent
        }
      }
      var names = Set<String>()
      for try await name in group { names.insert(name) }
      return names
    }
    #expect(names == Set([stem + ".png"] + (2...12).map { "\(stem) \($0).png" }))
    #expect(try Set(FileManager.default.contentsOfDirectory(atPath: dir.path)) == names)
  }
}

@Test func quickImageSkipsFilesLinksAndDirectories() async throws {
  try await withQuickFolder { dir in
    let fm = FileManager.default
    let existing = dir.appendingPathComponent("图.jpg")
    try Data([1]).write(to: existing)
    let link = dir.appendingPathComponent("图 2.jpg")
    try fm.createSymbolicLink(at: link, withDestinationURL: existing)
    let dangling = dir.appendingPathComponent("图 3.jpg")
    let missing = dir.appendingPathComponent("missing")
    try fm.createSymbolicLink(at: dangling, withDestinationURL: missing)
    try fm.createDirectory(
      at: dir.appendingPathComponent("图 4.jpg"), withIntermediateDirectories: false)
    let saved = try await QuickImageWriter.write(Data([2]), in: dir, stem: "图", suffix: "jpg")
    #expect(saved.lastPathComponent == "图 5.jpg")
    #expect(try Data(contentsOf: saved) == Data([2]))
    #expect(try Data(contentsOf: existing) == Data([1]))
    #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == existing.path)
    #expect(try fm.destinationOfSymbolicLink(atPath: dangling.path) == missing.path)
    #expect(!fm.fileExists(atPath: missing.path))
    #expect(try fm.contentsOfDirectory(atPath: dir.path).count == 5)
  }
}

@Test func quickImageRejectsInvalidComponentsAndCleansUpAfterFailure() async throws {
  try await withQuickFolder { root in
    let fm = FileManager.default
    let dir = root.appendingPathComponent("chosen", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    for (stem, suffix) in [
      ("", "png"), (" ", "png"), (".", "png"), ("..", "png"), ("../out", "png"),
      ("a/b", "png"), ("a\\b", "png"), ("a:b", "png"), ("x\0y", "png"), ("a", ""),
      ("a", "../jpg"), ("a", "png\0"), ("a", ".png"), (String(repeating: "a", count: 4096), "png"),
    ] {
      await #expect(throws: (any Error).self) {
        try await QuickImageWriter.write(Data([3]), in: dir, stem: stem, suffix: suffix)
      }
    }
    await #expect(throws: (any Error).self) {
      try await QuickImageWriter.write(Data(), in: dir, stem: "图", suffix: "png")
    }
    #expect(try fm.contentsOfDirectory(atPath: root.path) == ["chosen"])
    #expect(try fm.contentsOfDirectory(atPath: dir.path).isEmpty)
    let alias = root.appendingPathComponent("alias", isDirectory: true)
    try fm.createSymbolicLink(at: alias, withDestinationURL: dir)
    await #expect(throws: (any Error).self) {
      try await QuickImageWriter.write(Data([4]), in: alias, stem: "图", suffix: "png")
    }
    #expect(try fm.contentsOfDirectory(atPath: dir.path).isEmpty)
  }
}

@Test func quickImageCancelledBeforeWritingLeavesNothing() async throws {
  try await withQuickFolder { dir in
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await QuickImageWriter.write(Data([1]), in: dir, stem: "截图", suffix: "png")
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
    #expect(files.isEmpty)
  }
}
