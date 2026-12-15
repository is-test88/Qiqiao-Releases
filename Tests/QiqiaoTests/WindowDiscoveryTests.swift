import Foundation
import Testing

@testable import Qiqiao

@Test func windowDiscoveryTiesFirstSightingsAndPreservesInputOrder() {
  var discovery = WindowDiscovery<Int>()
  let launch = Date(timeIntervalSince1970: 100)
  let first = discovery.observe([(9, launch, 4), (7, launch, 3), (9, launch, 4)])
  #expect(first == [1, 1, 1])
  let next = discovery.observe([
    (7, launch, 3), (9, launch, 8), (9, launch, 4), (9, launch, 8), (7, launch, 5),
  ])
  #expect(next == [1, 2, 1, 2, 2])
  let reordered = discovery.observe([(7, launch, 5), (9, launch, 4), (7, launch, 3)])
  #expect(reordered == [2, 1, 1])
}

@Test func windowDiscoveryDistinguishesProcessRelaunchAndHandleReuse() {
  var discovery = WindowDiscovery<Int>()
  let original = Date(timeIntervalSince1970: 100)
  let restarted = original.addingTimeInterval(0.001)
  _ = discovery.observe([(12, original, 7)])
  let shared = discovery.observe([(13, original, 7), (12, original, 7)])
  #expect(shared == [2, 1])
  let replaced = discovery.observe([(12, restarted, 7), (13, original, 7)])
  #expect(replaced == [3, 2])
}

@Test func windowDiscoveryTreatsReappearingWindowsAsNewAfterAbsenceOrEmptyScan() {
  var discovery = WindowDiscovery<String>()
  let launch = Date(timeIntervalSince1970: 100)
  let a = (pid_t(1), launch, "a")
  let b = (pid_t(1), launch, "b")
  _ = discovery.observe([a, b])
  _ = discovery.observe([b])
  let reappeared = discovery.observe([a, b])
  #expect(reappeared == [3, 1])
  let cleared = discovery.observe([])
  #expect(cleared.isEmpty)
  let fresh = discovery.observe([b, a])
  #expect(fresh == [5, 5])
}

@Test func windowDiscoveryReleasesRetiredHandlesWithoutKeepingHistory() {
  var discovery = WindowDiscovery<NSObject>()
  let launch = Date(timeIntervalSince1970: 100)
  weak var previous: NSObject?
  for _ in 0..<256 {
    let handle = NSObject()
    _ = discovery.observe([(3, launch, handle)])
    #expect(previous == nil)
    previous = handle
  }
  #expect(previous != nil)
  _ = discovery.observe([])
  #expect(previous == nil)
}

@Test func windowDiscoveryRetainsOnlyUnobservedHandlesForOneIncompleteScan() {
  var discovery = WindowDiscovery<Int>()
  let launch = Date(timeIntervalSince1970: 100)
  let a = (pid_t(1), launch, 1)
  let b = (pid_t(1), launch, 2)
  let c = (pid_t(1), launch, 3)
  let other = (pid_t(2), launch, 1)
  _ = discovery.observe([a, b, other])
  let partial = discovery.observe([b, c, b], missing: [1: launch])
  #expect(partial == [1, 2, 1])
  let recovered = discovery.observe([c, a, b, other])
  #expect(recovered == [2, 1, 1, 3])
  _ = discovery.observe([b], missing: [1: launch])
  _ = discovery.observe([b], missing: [1: launch])
  let expired = discovery.observe([a, b, c])
  #expect(expired == [6, 1, 6])
}

@Test func windowDiscoveryDoesNotCarryMissingHandlesPastClosureExclusionOrRestart() {
  var discovery = WindowDiscovery<Int>()
  let launch = Date(timeIntervalSince1970: 100)
  let restart = launch.addingTimeInterval(1)
  let a = (pid_t(1), launch, 1)
  let b = (pid_t(2), launch, 2)
  _ = discovery.observe([a, b])
  let missing = discovery.observe([], missing: [1: launch, 2: restart])
  #expect(missing.isEmpty)
  let recovered = discovery.observe([a, (2, restart, 2)])
  #expect(recovered == [1, 3])
  // Neither an explicitly omitted owner nor an earlier deferred key survives a complete scan.
  _ = discovery.observe([], missing: [1: launch])
  _ = discovery.observe([])
  let fresh = discovery.observe([a, (2, restart, 2)])
  #expect(fresh == [6, 6])
}

@MainActor @Test func windowDiscoveryCancelledScanDoesNotConsumeDeferredHistory() async {
  var discovery = WindowDiscovery<Int>()
  let launch = Date(timeIntervalSince1970: 100)
  let a = (pid_t(1), launch, 1)
  _ = discovery.observe([a])
  _ = discovery.observe([], missing: [1: launch])
  let ignored = await Task { @MainActor in
    withUnsafeCurrentTask { $0?.cancel() }
    return discovery.observe([(1, launch, 2)])
  }.value
  #expect(ignored.isEmpty)
  let recovered = discovery.observe([a, (1, launch, 2)])
  #expect(recovered == [1, 3])
}

@Test func windowDiscoveryReleasesUnconfirmedHandleAfterOneGraceRound() {
  var discovery = WindowDiscovery<NSObject>()
  let launch = Date(timeIntervalSince1970: 100)
  weak var retired: NSObject?
  do {
    let handle = NSObject()
    retired = handle
    _ = discovery.observe([(1, launch, handle)])
  }
  _ = discovery.observe([], missing: [1: launch])
  #expect(retired != nil)
  _ = discovery.observe([], missing: [1: launch])
  #expect(retired == nil)
}
