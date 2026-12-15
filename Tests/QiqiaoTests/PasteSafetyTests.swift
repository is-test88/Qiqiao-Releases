import AppKit
import Testing

@testable import Qiqiao

@Test func pasteActivationRequiresCurrentIntent() {
  let target = getpid() + 1
  let check = PasteCheck(pid: target, change: 37)
  #expect(check.canActivate(front: getpid(), current: 37, active: true, cancelled: false))
  #expect(check.canActivate(front: target, current: 37, active: true, cancelled: false))
  #expect(!check.canActivate(front: target + 1, current: 37, active: true, cancelled: false))
  #expect(!check.canActivate(front: nil, current: 37, active: true, cancelled: false))
  #expect(!check.canActivate(front: getpid(), current: 38, active: true, cancelled: false))
  #expect(!check.canActivate(front: getpid(), current: 37, active: false, cancelled: false))
  #expect(!check.canActivate(front: target, current: 37, active: true, cancelled: true))
  #expect(!check.allowed(front: target, current: 37, focused: true, modifiers: .function))
}

@Test func queueConfirmationBelongsToOneOccurrence() {
  let a = UUID()
  let b = UUID()
  var queue = PasteQueue()
  for id in [a, a, b, a, b] { queue.enqueue(id) }
  queue.prepare(a, change: 11)
  let stale = queue.confirm(current: 12)
  #expect(!stale && queue.prepared == nil)
  #expect(queue.ids == [a, a, b, a, b] && queue.completed.isEmpty)
  queue.prepare(a, change: 13)
  queue.remove(at: 4)
  #expect(queue.prepared == a)
  queue.remove(at: 0)
  #expect(queue.prepared == nil && queue.ids == [a, b, a])
  queue.prepare(a, change: 14)
  queue.confirm(current: 14)
  queue.confirm(current: 14)
  #expect(queue.ids == [b, a] && queue.completed == [a])
  queue.prepare(b, change: 15)
  queue.undo()
  #expect(queue.ids == [a, b, a] && queue.prepared == nil)
}

@Test @MainActor func interruptedPasteRetainsQueue() {
  let model = Model()
  let id = UUID()
  model.queue.enqueue(id)
  model.queue.prepare(id, change: 21)
  let task = Task<Void, Never> {}
  model.pasteTask = task
  model.cancelPendingPaste()
  #expect(task.isCancelled && model.pasteTask == nil)
  model.queue.confirm(current: 21)
  #expect(model.queue.ids == [id] && model.queue.completed.isEmpty)
}

@Test @MainActor func pasteUsesVersionFromPrivateBoardWrite() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let clip = Clip(
    parts: [[NSPasteboard.PasteboardType.string.rawValue: Data("test".utf8)]],
    title: "test", source: "synthetic", size: 4)
  for plain in [false, true] {
    let version = try #require(clip.restoreVersion(to: board, plainOnly: plain))
    #expect(board.changeCount == version)
    #expect(board.string(forType: .string) == "test")
    var queue = PasteQueue()
    queue.enqueue(clip.id)
    queue.prepare(clip.id, change: version)
    board.clearContents()
    board.setString("replacement", forType: .string)
    queue.confirm(current: board.changeCount)
    #expect(queue.ids == [clip.id] && queue.prepared == nil)
  }
}

@Test func queueDirectionInvalidatesEvenAnIdenticalHeadAndRejectsStaleMenus() {
  let a = UUID(), b = UUID()
  var queue = PasteQueue()
  queue.enqueue(contentsOf: [a, b, a])
  let menu = queue.revision
  queue.prepare(a, change: 1)
  let flipped = queue.flip(expected: menu)
  #expect(flipped && queue.newestFirst && queue.ids == [a, b, a])
  #expect(queue.prepared == nil)
  let stale = queue.flip(expected: menu)
  #expect(!stale && queue.newestFirst)
  let advanced = queue.confirm(current: 1)
  #expect(!advanced && queue.completed.isEmpty)
  queue.prepare(a, change: 2)
  queue.enqueue(a)
  #expect(queue.prepared == nil && queue.ids == [a, a, b, a])
}

@Test func queueDirectionPreservesProgressUndoAndBatchOrdering() {
  let a = UUID(), b = UUID(), c = UUID(), d = UUID()
  var queue = PasteQueue()
  queue.enqueue(contentsOf: [a, b, c])
  queue.prepare(a, change: 3)
  queue.confirm(current: 3)
  let flipped = queue.flip(expected: queue.revision)
  #expect(flipped && queue.ids == [c, b] && queue.completed == [a])
  queue.enqueue(contentsOf: [d, a])
  #expect(queue.ids == [a, d, c, b])
  queue.undo()
  #expect(queue.completed.isEmpty && queue.ids == [a, a, d, c, b])
  queue.remove(at: 1)
  let restored = queue.flip(expected: queue.revision)
  #expect(restored && !queue.newestFirst && queue.ids == [b, c, d, a])
  queue.prepare(b, change: 4)
  queue.enqueue(contentsOf: [d, c])
  #expect(queue.prepared == b && queue.ids == [b, c, d, a, d, c])
}
