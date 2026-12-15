import Foundation
import Testing
@testable import Qiqiao

@MainActor @Test func quickDestinationDefaultsToSessionAndForgetsWithoutTouchingFiles() async throws {
  let key = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: key))
  defer { defaults.removePersistentDomain(forName: key) }
  var stored: QuickLocation?
  var reads = 0
  var changes = 0
  func launch() -> QuickDestination {
    QuickDestination(defaults: defaults, read: { reads += 1; return stored },
                     replace: { changes += 1; stored = $0 })
  }
  let folder = QuickLocation(name: "设计稿", bookmark: Data([9]))
  let a = launch()
  try await a.set(folder, remember: false)
  #expect(a.folder == folder)
  let b = launch()
  try await b.load()
  #expect(b.folder == nil && reads == 0 && changes == 0)
  try await b.set(folder, remember: true)
  let c = launch()
  #expect(c.remembered && c.folder == nil && reads == 0)
  try await c.load()
  #expect(c.folder == folder && reads == 1)
  try await c.set(nil, remember: false)
  #expect(c.folder == nil && stored == nil && changes == 2)
  #expect(!launch().remembered)
}

@MainActor @Test func quickDestinationFailedChangesKeepPriorAuthorization() async throws {
  let key = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: key))
  defer { defaults.removePersistentDomain(forName: key) }
  let location = QuickLocation(name: "旧位置", bookmark: Data([1]))
  var locked = false
  let destination = QuickDestination(defaults: defaults, replace: { _ in
    if locked { throw CocoaError(.fileWriteNoPermission) }
  })
  try await destination.set(location, remember: true)
  locked = true
  for next in [nil, QuickLocation(name: "另一位置", bookmark: Data([2]))] {
    do {
      try await destination.set(next, remember: false)
      Issue.record("拒绝删除时不能切换为临时位置")
    } catch {}
    #expect(destination.needsReview && QuickDestination(defaults: defaults).needsReview)
    #expect(destination.folder == location && destination.remembered && !destination.busy)
  }
  let missing = QuickDestination(defaults: defaults, read: { nil })
  do {
    try await missing.load()
    Issue.record("记录缺失时必须显式恢复")
  } catch {}
  #expect(missing.remembered && missing.folder == nil && !missing.busy)
}

@MainActor @Test func quickDestinationCancellationKeepsLastConfirmedFolder() async throws {
  let id = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: id))
  defer { defaults.removePersistentDomain(forName: id) }
  let old = QuickLocation(name: "原位置", bookmark: Data([1]))
  var writes = 0
  let destination = QuickDestination(defaults: defaults, replace: { _ in writes += 1 })
  try await destination.set(old, remember: true)
  let cancelled = Task { try await destination.set(nil, remember: false) }
  cancelled.cancel()
  await #expect(throws: CancellationError.self) { try await cancelled.value }
  #expect(writes == 1 && destination.folder == old && destination.remembered)
  let reopened = QuickDestination(defaults: defaults, read: {
    withUnsafeCurrentTask { $0?.cancel() }
    return old
  })
  let reading = Task { try await reopened.load() }
  await #expect(throws: CancellationError.self) { try await reading.value }
  #expect(reopened.folder == nil && !reopened.needsReview && !reopened.busy)
}

@MainActor @Test func quickDestinationCommittedChangeSurvivesLateCancellation() async throws {
  let id = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: id))
  defer { defaults.removePersistentDomain(forName: id) }
  let target = QuickLocation(name: "新位置", bookmark: Data([1]))
  var stored: QuickLocation?
  let destination = QuickDestination(defaults: defaults, replace: { value in
    stored = value
    withUnsafeCurrentTask { $0?.cancel() }
  })
  try await Task { try await destination.set(target, remember: true) }.value
  let next = QuickDestination(defaults: defaults, read: { stored })
  try await next.load()
  #expect(next.folder == target && destination.folder == target && !next.needsReview)
}
