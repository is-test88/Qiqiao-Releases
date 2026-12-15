import AppKit
import Testing
@testable import Qiqiao

@MainActor private final class WatchFixture {
  let suite = "local.qiqiao.recording." + UUID().uuidString
  let defaults: UserDefaults
  let model: Model
  let board = NSPasteboard.withUniqueName()
  var id: String? = "test.writer"
  var reads = 0
  var readSignal: AsyncStream<Int>.Continuation?

  init(damaged: Bool = false) {
    defaults = UserDefaults(suiteName: suite)!
    if damaged { defaults.set(["bad/path"], forKey: "clipExcluded.v1") }
    model = Model(clipDefaults: defaults)
    start()
  }

  func start() {
    model.startWatching(board, trackForeground: true) { [weak self] in
      guard let self else { return nil }
      reads += 1
      readSignal?.yield(reads)
      return id.map { ($0, "sample") }
    }
  }

  func close() {
    model.record(false)
    board.releaseGlobally()
    defaults.removePersistentDomain(forName: suite)
  }

  func activate(_ next: String?) {
    id = next
    model.recordingForegroundChanged(next)
  }

  func write(_ text: String) throws {
    try #require(Clip.writePlain(text, to: board) != nil)
  }

  func waitForRecordedCopy() async throws {
    for _ in 0..<100 where model.history.entries.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  // The first callback marks the source check, before the asynchronous payload read.
  func awaitPoll(_ change: () throws -> Void) async throws {
    let (stream, signal) = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingOldest(1))
    let before = reads
    readSignal = signal
    defer { readSignal = nil; signal.finish() }
    try change()
    var events = stream.makeAsyncIterator()
    let event = await events.next()
    try #require(event == before + 1)
  }
}

@MainActor @Test(.timeLimit(.minutes(1)))
func recordingPrivacyActivationBeforePoll() async throws {
  let f = WatchFixture()
  defer { f.close() }
  #expect(f.model.exclusions.add("app.private"))
  for source in ["com.apple.Passwords", "APP.PRIVATE", nil] {
    f.activate(source)
    try f.write("private")
    f.activate("app.public")
    try await Task.sleep(for: .milliseconds(100))
    #expect(f.model.history.entries.isEmpty)
  }
  try await f.awaitPoll {
    try f.write("ordinary")
    f.activate("another.public")
    f.activate("another.public")
  }
  try await f.waitForRecordedCopy()
  #expect(f.model.history.entries.map(\.title) == ["ordinary"])
}

@MainActor @Test(.timeLimit(.minutes(1)))
func recordingPrivacyPollBeforeActivation() async throws {
  let f = WatchFixture()
  defer { f.close() }
  f.activate("org.keepass.test")
  try await f.awaitPoll {
    try f.write("private")
    f.id = "sample.editor"
  }
  #expect(f.model.history.entries.isEmpty)
  try await f.awaitPoll {
    try f.write("public")
    f.activate("sample.editor")
  }
  try await f.waitForRecordedCopy()
  #expect(f.model.history.entries.map(\.title) == ["public"])
}

@MainActor @Test(.timeLimit(.minutes(1)))
func recordingPrivacyRepairAndPendingRemoval() async throws {
  let f = WatchFixture(damaged: true)
  defer { f.close() }
  #expect(!f.model.recording && f.model.editingClipPrivacy)
  f.model.exclusions.clear()
  #expect(!f.model.recording)
  #expect(f.model.exclusions.add("test.writer"))
  f.start()
  try f.write("before removal")
  f.model.exclusions.remove("TEST.WRITER")
  try await Task.sleep(for: .milliseconds(150))
  #expect(f.model.history.entries.isEmpty)
  try await f.awaitPoll { try f.write("after removal") }
  try await f.waitForRecordedCopy()
  #expect(f.model.history.entries.map(\.title) == ["after removal"])
}

@MainActor @Test(.timeLimit(.minutes(1)))
func recordingPrivacyTimedResume() async throws {
  let f = WatchFixture()
  let (reads, signal) = AsyncStream<Int>.makeStream()
  var events = reads.makeAsyncIterator()
  f.readSignal = signal
  defer { signal.finish(); f.close() }

  // The saved foreground callback is invoked synchronously when startWatching
  // reattaches. Await that event instead of racing another MainActor timer.
  let before = f.reads
  let earliest = ContinuousClock.now + .seconds(1)
  f.model.pauseRecording(seconds: 1)
  try f.write("paused")
  let pausedVersion = f.board.changeCount
  #expect(!f.model.recording && f.model.resumeTime != nil)
  let restarted = await events.next()
  try #require(restarted == before + 1)
  #expect(ContinuousClock.now >= earliest)
  #expect(f.model.recording && f.model.resumeTime == nil)
  #expect(f.model.history.entries.isEmpty)

  // The paused version must be the baseline, not a skipped pending copy.
  try f.write("resumed")
  let resumedVersion = f.board.changeCount
  let polled = await events.next()
  try #require(polled == before + 2)
  #expect(f.model.unobservedChanges == max(0, resumedVersion - pausedVersion - 1))
  try await f.waitForRecordedCopy()
  #expect(f.model.history.entries.map(\.title) == ["resumed"])

  // A second, independently named board provides a live control: its later
  // timer must actually resume before we check the cancelled timer.
  let control = WatchFixture()
  let (resumes, resumeSignal) = AsyncStream<Int>.makeStream()
  var controlEvents = resumes.makeAsyncIterator()
  control.readSignal = resumeSignal
  defer { resumeSignal.finish(); control.close() }
  let stoppedAt = f.reads
  f.model.pauseRecording(seconds: 1)
  f.model.record(false)
  control.model.pauseRecording(seconds: 1)
  let resumed = await controlEvents.next()
  try #require(resumed != nil && control.model.recording)
  #expect(f.reads == stoppedAt)
  #expect(!f.model.recording && f.model.resumeTime == nil)
  #expect(f.model.history.entries.map(\.title) == ["resumed"])
}

@MainActor @Test(.timeLimit(.minutes(1)))
func recordingWaitsForEmptyGenerationWithoutAnotherChangeCount() async throws {
  let f = WatchFixture()
  defer { f.close() }
  var generation = 0
  try await f.awaitPoll { generation = f.board.clearContents() }
  #expect(f.model.history.entries.isEmpty)
  // The first poll observed the clear. Publishing into the same generation does not bump it.
  try #require(f.board.setString("延迟写入", forType: .string))
  try #require(f.board.changeCount == generation)
  for _ in 0..<30 where f.model.history.entries.isEmpty {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(f.model.history.entries.map(\.title) == ["延迟写入"])
  let reads = f.reads
  try await Task.sleep(for: .milliseconds(150))
  #expect(f.reads == reads)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func recordingEmptyGenerationStaysBoundedAndRejectsLateWrites() async throws {
  let f = WatchFixture()
  defer { f.close() }
  let before = f.reads
  try await f.awaitPoll { _ = f.board.clearContents() }
  try await Task.sleep(for: .milliseconds(300))
  #expect(f.reads - before <= 3)
  let reads = f.reads
  try #require(f.board.setString("来得太晚", forType: .string))
  try await Task.sleep(for: .milliseconds(150))
  #expect(f.reads == reads && f.model.history.entries.isEmpty)
  try await f.awaitPoll { try f.write("新一代") }
  try await f.waitForRecordedCopy()
  #expect(f.model.history.entries.map(\.title) == ["新一代"])
}

@MainActor @Test(.timeLimit(.minutes(1)))
func recordingEmptyGenerationDoesNotCrossPrivacyOrOwnershipChanges() async throws {
  let f = WatchFixture()
  defer { f.close() }
  for event in 0..<6 {
    try await f.awaitPoll { _ = f.board.clearContents() }
    switch event {
    case 0:
      f.activate("other.writer")
      f.activate("test.writer")
    case 1:
      f.activate("com.apple.Passwords")
      f.activate("test.writer")
    case 2:
      #expect(f.model.exclusions.add("test.writer"))
      f.model.exclusions.remove("test.writer")
    case 3:
      f.model.markCopy(version: f.board.changeCount)
    case 4:
      f.model.record(false)
      f.start()
    default:
      let protected = NSPasteboardItem()
      try #require(protected.setString("不记录", forType: .string))
      try #require(protected.setString("", forType: .init("org.nspasteboard.ConcealedType")))
      try #require(f.board.writeObjects([protected]))
    }
    if event != 5 { try #require(f.board.setString("不记录", forType: .string)) }
    try await Task.sleep(for: .milliseconds(140))
    #expect(f.model.history.entries.isEmpty)
  }
  try await f.awaitPoll { try f.write("正常") }
  try await f.waitForRecordedCopy()
  #expect(f.model.history.entries.map(\.title) == ["正常"])
}
