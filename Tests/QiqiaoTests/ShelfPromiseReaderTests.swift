import Foundation
import Testing

@testable import Qiqiao

@MainActor struct ShelfPromiseReaderTests {
  private typealias Source = ShelfPromiseReader.Source
  private typealias Failure = ShelfPromiseReader.Failure
  private typealias Callback = @Sendable (URL, Error?) -> Void

  private func isolated(_ body: (ShelfPromiseDirectory) async throws -> Void) async throws {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    try await body(ShelfPromiseDirectory(pool: .init(in: root)))
  }

  @Test func synchronousStartAndLegacyFilesPreserveDeclaredOrder() async throws {
    try await isolated { directory in
      let urls = ["a", "b", "c"].map { directory.url.appendingPathComponent($0) }
      for url in urls { try Data([42]).write(to: url) }
      var starts = [URL]()
      var counts = [Int]()
      var deliver: Callback?
      let first: Source = { destination, _, reader in
        starts.append(destination)
        deliver = reader
        return ["b", "a"]
      }
      let second: Source = { destination, queue, reader in
        starts.append(destination)
        reader(urls[2], nil)
        if let deliver {
          queue.addOperation {
            deliver(urls[0], nil)
            deliver(urls[1], nil)
          }
        }
        return ["c"]
      }
      let task = try ShelfPromiseReader.start([first, second], in: directory) { counts.append($0) }
      #expect(starts == [directory.url, directory.url])
      let results = try await task.value
      #expect(results == [[urls[1], urls[0]], [urls[2]]])
      #expect(counts == [1, 2, 3])
    }
  }

  @Test func rejectsDuplicateOrInvalidManifestAndOverLimitBeforeWaiting() async throws {
    try await isolated { directory in
      let many = (0..<33).map(String.init)
      let batches: [[[String]]] = [
        [], [[]], [["."]], [["../a"]], [["a"], ["A"]], [["b", "b"]], [many],
        [Array(many.prefix(32)), ["last"]], many.map { [$0] },
      ]
      for batch in batches {
        let sources: [Source] = batch.map { group in { _, _, _ in group } }
        do {
          let task = try ShelfPromiseReader.start(sources, in: directory) { _ in }
          task.cancel()
          Issue.record("Accepted an invalid list of promised files")
        } catch is Failure {}
      }
    }
  }

  @Test func checkedInsideCallbackAndErrorsCannotSucceedPartially() async throws {
    try await isolated { directory in
      let url = directory.url.appendingPathComponent("first")
      try Data([5]).write(to: url)
      let bad = directory.url.appendingPathComponent("absent")
      let cases: [Source] = [
        { _, _, read in
          read(url, nil)
          read(url, nil)
          return ["first"]
        },
        { _, _, read in
          read(url, nil)
          read(url, CocoaError(.userCancelled))
          return ["first", "next"]
        },
        { _, _, read in
          read(url, nil)
          read(url, nil)
          return ["first", "next"]
        },
        { _, _, read in
          read(url, nil)
          return ["other"]
        },
        { _, _, read in
          read(bad, nil)
          return ["absent"]
        },
      ]
      for source in cases {
        let task = try ShelfPromiseReader.start([source], in: directory, timeout: .seconds(2)) {
          _ in
        }
        do {
          _ = try await task.value
          Issue.record("Accepted a partial or invalid delivery")
        } catch Failure.timeout {
          Issue.record("A failed callback must end the wait immediately")
        } catch {}
      }
    }
  }

  @Test func cancellationAndTimeoutDoNotReviveAfterLateDelivery() async throws {
    try await isolated { directory in
      for cancel in [true, false] {
        var late: Callback?
        let source: Source = { _, _, reader in
          late = reader
          return ["late"]
        }
        var counts = [Int]()
        let task = try ShelfPromiseReader.start(
          [source], in: directory, timeout: cancel ? .seconds(5) : .milliseconds(20)
        ) { counts.append($0) }
        if cancel { task.cancel() }
        do {
          _ = try await task.value
          Issue.record("A missing delivery must not succeed")
        } catch is CancellationError {
          #expect(cancel)
        } catch Failure.timeout {
          #expect(!cancel)
        }
        let send = try #require(late)
        let url = directory.url.appendingPathComponent("late")
        try Data([3]).write(to: url)
        send(url, nil)
        await Task.yield()
        #expect(counts.isEmpty)
        directory.discard(url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
      }
    }
  }

  @Test func enforcesCombinedByteBudgetWithSparseFiles() async throws {
    try await isolated { directory in
      let large = directory.url.appendingPathComponent("large")
      let small = directory.url.appendingPathComponent("small")
      try Data([1]).write(to: small)
      try Data().write(to: large)
      let file = try FileHandle(forWritingTo: large)
      try file.truncate(atOffset: 512 * 1024 * 1024)
      try file.close()
      let first: Source = { _, _, read in
        read(large, nil)
        return ["large"]
      }
      let second: Source = { _, _, read in
        read(small, nil)
        return ["small"]
      }
      let exact = try ShelfPromiseReader.start([first], in: directory) { _ in }
      let result = try await exact.value
      #expect(result == [[large]])
      let over = try ShelfPromiseReader.start([first, second], in: directory) { _ in }
      do {
        _ = try await over.value
        Issue.record("Accepted more than 512 MiB")
      } catch Failure.size {}
    }
  }

  private func sparse(_ url: URL, bytes: UInt64) throws {
    try Data().write(to: url)
    let file = try FileHandle(forWritingTo: url)
    try file.truncate(atOffset: bytes)
    try file.close()
  }

  // The directory refuses some deliveries inside the callback, before the shared
  // budget runs. Each refusal must still name a reason the user can act on.
  @Test func namesTheReasonWhenTheDirectoryRefusesADelivery() async throws {
    try await isolated { directory in
      let large = directory.url.appendingPathComponent("large")
      try sparse(large, bytes: 512 * 1024 * 1024 + 1)
      let oversized: Source = { _, _, read in
        read(large, nil)
        return ["large"]
      }
      do {
        _ = try await ShelfPromiseReader.start([oversized], in: directory) { _ in }.value
        Issue.record("Accepted one file over 512 MiB")
      } catch Failure.size {
        #expect(!FileManager.default.fileExists(atPath: large.path))
      }

      // A link arrives instead of the promised regular file. Its target is not
      // part of this delivery and must survive the refusal.
      let outside = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: outside) }
      try Data([7]).write(to: outside)
      let link = directory.url.appendingPathComponent("link")
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
      let linked: Source = { _, _, read in
        read(link, nil)
        return ["link"]
      }
      do {
        _ = try await ShelfPromiseReader.start([linked], in: directory) { _ in }.value
        Issue.record("Accepted a link as a promised file")
      } catch Failure.invalid {
        #expect(try Data(contentsOf: outside) == Data([7]))
      }
    }
  }
}
