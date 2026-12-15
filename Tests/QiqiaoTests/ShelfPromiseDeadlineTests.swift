import Foundation
import Synchronization
import Testing

@testable import Qiqiao

@MainActor struct ShelfPromiseDeadlineTests {
  enum Delivery: CaseIterable, Sendable {
    case complete, missing, late, duplicate, providerError
  }

  private final class Clock: Sendable {
    let instant = Mutex(ContinuousClock.now)

    func expire() {
      instant.withLock { $0 = $0.advanced(by: .seconds(1)) }
    }
  }

  @Test(arguments: Delivery.allCases)
  func deadlineDependsOnDeliveryBeforeSourceReturns(_ delivery: Delivery) async throws {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = try ShelfPromiseDirectory(pool: .init(in: root))
    let first = directory.url.appendingPathComponent("first")
    let second = directory.url.appendingPathComponent("second")
    try Data([1]).write(to: first)
    try Data([2]).write(to: second)

    let clock = Clock()
    let source: ShelfPromiseReader.Source = { _, _, read in
      read(first, nil)
      switch delivery {
      case .complete: read(second, nil)
      case .missing: break
      case .late:
        clock.expire()
        read(second, nil)
      case .duplicate: read(first, nil)
      case .providerError: read(second, CocoaError(.fileReadUnknown))
      }
      // The main actor cannot drain the stream until the synchronous source returns.
      if delivery != .late { clock.expire() }
      return ["second", "first"]
    }
    let task = try ShelfPromiseReader.start(
      [source], in: directory, timeout: .milliseconds(100),
      now: { clock.instant.withLock { $0 } }
    ) { _ in }
    do {
      let groups = try await task.value
      #expect(delivery == .complete)
      #expect(groups == [[second, first]])
    } catch let error as ShelfPromiseReader.Failure {
      switch (delivery, error) {
      case (.missing, .timeout), (.late, .timeout), (.duplicate, .duplicate),
        (.providerError, .provider):
        break
      default:
        Issue.record("Unexpected result for \(delivery): \(error)")
      }
    }
  }
}
