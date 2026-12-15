import Testing

@testable import Qiqiao

@Test func cutoutAndRotationUndoIndependently() {
  var edits = ImageEdits()
  edits.change { $0.transform.apply(.right) }
  let rotated = edits.current
  #expect(rotated != .init())
  edits.change { $0.cutout = true }
  let removed = edits.current
  edits.change { $0.cutout = false }
  #expect(edits.current == rotated)
  edits.undo()
  #expect(edits.current == removed)
  edits.change { $0.cutout = true }
  #expect(edits.canRedo)
  edits.redo()
  #expect(edits.current == rotated)
  edits.undo()
  edits.change { $0 = .init() }
  #expect(!edits.canRedo)
  edits.undo()
  #expect(edits.current == removed)
  edits.undo()
  edits.undo()
  #expect(edits.current == .init())
  #expect(!edits.canUndo)
}
