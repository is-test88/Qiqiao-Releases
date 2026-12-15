import AppKit
import Testing

@testable import Qiqiao

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["QIQIAO_RATE_STUDY"] == "1"))
func isolatedCopyCadence() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  for (rate, count) in [(1, 10), (2, 300), (5, 50), (10, 100)] {
    let model = Model()
    var reads = 0
    var pending: ContinuousClock.Instant?
    var delays: [Duration] = []
    model.startWatching(board, trackForeground: true) {
      reads += 1
      if let written = pending {
        delays.append(written.duration(to: .now))
        pending = nil
      }
      return ("local.qiqiao.synthetic", "测试来源")
    }
    defer { model.record(false) }
    let start = ContinuousClock.now
    var maximumLag = Duration.zero
    for i in 0..<count {
      let deadline = start.advanced(by: .milliseconds(1000 * i / rate))
      try await Task.sleep(until: deadline, clock: .continuous)
      maximumLag = max(maximumLag, deadline.duration(to: .now))
      board.clearContents()
      pending = .now
      try #require(board.setString("QQ-\(rate)-\(i)", forType: .string))
    }
    try await Task.sleep(for: .milliseconds(650))
    model.record(false)
    let before = reads
    board.clearContents()
    board.setString("not recorded", forType: .string)
    try await Task.sleep(for: .milliseconds(400))
    #expect(reads == before)
    let actual = model.history.entries.map(\.title)
    let expected = (0..<count).reversed().map { "QQ-\(rate)-\($0)" }
    let missing = Set(expected).subtracting(actual).count
    let times = delays.sorted()
    try #require(!times.isEmpty)
    let p95 = times[(times.count * 95 - 1) / 100]
    print(
      "QQRATE hz=\(rate) count=\(count) missing=\(missing) gaps=\(model.unobservedChanges) writerLag=\(maximumLag) sampled=\(times.count) pollP95=\(p95) pollMax=\(times.last!)"
    )
    #expect(Set(actual).isSubset(of: Set(expected)))
    if rate == 2 {
      #expect(times.count == count)
      let ordered = actual == expected
      #expect(ordered)
    }
  }
}

@MainActor @Test func recordingGapAndStop() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let model = Model()
  defer { model.record(false) }
  var reads = 0
  board.clearContents()
  board.setString("before", forType: .string)
  model.startWatching(board) {
    reads += 1
    return reads == 1 ? ("com.apple.Passwords", "excluded") : ("local.qiqiao.synthetic", "sample")
  }
  func write(_ text: String) {
    board.clearContents()
    board.setString(text, forType: .string)
  }
  func waitForRead(_ target: Int) async throws {
    for _ in 0..<100 {
      if reads >= target { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    Issue.record("未读到预期的剪贴板变化")
  }
  write("excluded")
  try await waitForRead(1)
  #expect(model.history.entries.isEmpty)
  write("intermediate")
  write("newest")
  try await waitForRead(2)
  // Source validation precedes the queued read. Stop only after its result arrives.
  for _ in 0..<100 where model.history.entries.isEmpty {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(model.history.entries.map(\.title) == ["newest"])
  #expect(model.unobservedChanges == 1)
  model.record(false)
  write("paused")
  try await Task.sleep(for: .milliseconds(350))
  #expect(reads == 2)
  #expect(model.history.entries.count == 1)
}
