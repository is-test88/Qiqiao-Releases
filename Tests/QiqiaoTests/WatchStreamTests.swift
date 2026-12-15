import Foundation
import Testing

@testable import Qiqiao

private enum StreamTestError: Error { case timeout }

@MainActor private func waitForWatch(_ condition: () -> Bool) async throws {
  let end = ContinuousClock.now.advanced(by: .seconds(10))
  while !condition() {
    if ContinuousClock.now >= end { throw StreamTestError.timeout }
    try await Task.sleep(for: .milliseconds(25))
  }
}

private func streamFolder() throws -> URL {
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
  return url
}

@MainActor @Test func watchStreamBuffersWritesDuringReadinessAndRetriesChangedFiles() async throws {
  let folder = try streamFolder()
  defer { try? FileManager.default.removeItem(at: folder) }
  let existing = folder.appending(path: "existing")
  try Data([1]).write(to: existing)
  let file = folder.appending(path: "new")
  var attempts = [Int64]()
  var accepted = [WatchItem]()
  let task = Task {
    try await WatchStream.run(folder: folder, filter: .all, keyword: "") { items in
      if items.isEmpty {
        // Events during a suspended receiver must not be lost.
        try? Data().write(to: file)
        try? await Task.sleep(for: .milliseconds(50))
        try? Data([1]).write(to: file)
        return true
      }
      attempts.append(items[0].stamp.size)
      if attempts.count == 1 {
        try? Data([1, 2, 3]).write(to: file)
        return false
      }
      accepted += items
      return true
    }
  }
  defer { task.cancel() }
  try await waitForWatch { !accepted.isEmpty }
  #expect(attempts == [1, 3])
  #expect(accepted.map(\.url) == [file])
  try FileManager.default.moveItem(at: file, to: folder.appending(path: "renamed"))
  try Data([2]).write(to: existing)
  try Data([1]).write(to: folder.appending(path: "another"))
  try await waitForWatch { accepted.count >= 2 }
  #expect(accepted.map { $0.url.lastPathComponent } == ["new", "another"])
  task.cancel()
  _ = await task.result
}

@MainActor @Test func watchStreamSplitsBurstsAndRejectsReplacedDirectory() async throws {
  let root = try streamFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appending(path: "watched")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  var ready = false
  var deliveries = [String]()
  var failed = false
  let task = Task {
    do {
      try await WatchStream.run(folder: folder, filter: .pdf, keyword: "") { items in
        if items.isEmpty {
          ready = true
          return true
        }
        #expect(items.count <= 32)
        deliveries += items.map { $0.url.lastPathComponent }
        return true
      }
    } catch {
      failed = !Task.isCancelled
    }
  }
  defer { task.cancel() }
  try await waitForWatch { ready }
  for number in 0..<35 {
    try Data([1]).write(to: folder.appending(path: "\(number).pdf"))
  }
  try await waitForWatch { deliveries.count >= 35 }
  #expect(Set(deliveries).count == 35 && deliveries.count == 35)
  try FileManager.default.moveItem(at: folder, to: root.appending(path: "moved"))
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  try Data([2]).write(to: folder.appending(path: "replacement.pdf"))
  try await waitForWatch { failed }
  #expect(!deliveries.contains("replacement.pdf"))
  await task.value
}

@MainActor @Test func watchStreamStopsWhenFolderDeletedDuringReadinessRetry() async throws {
  let folder = try streamFolder()
  defer { try? FileManager.default.removeItem(at: folder) }
  var calls = 0
  var failed = false
  let task = Task {
    do {
      try await WatchStream.run(folder: folder, filter: .all, keyword: "") { _ in
        calls += 1
        if calls == 1 { try? FileManager.default.removeItem(at: folder) }
        return false
      }
    } catch {
      failed = !Task.isCancelled
    }
  }
  defer { task.cancel() }
  try await waitForWatch { failed }
  #expect(calls == 1)
  await task.value
}
