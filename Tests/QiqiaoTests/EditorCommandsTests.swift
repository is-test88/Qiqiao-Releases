import SwiftUI
import Testing

@testable import Qiqiao

@Test func editorToolBindingsAreUniqueAndComplete() {
  let tools = EditorCommands.tools
  #expect(tools.map(\.id) == Array("v1234567890"))
  #expect(tools.first?.ink == nil)
  #expect(Set(tools.compactMap(\.ink)) == Set(Ink.allCases))
  #expect(tools.compactMap(\.ink) == [.box, .ellipse, .line, .arrow, .pen, .mosaic, .redact, .highlight, .label, .number])
  #expect(Set(tools.map(\.id)).isDisjoint(with: Set("cotzps")))
}

@Test func editorShortcutsYieldToTypingAndModalActions() {
  for state in 0..<16 {
    let commands = EditorCommands(
      typing: state & 1 != 0, dragging: state & 2 != 0,
      picking: state & 4 != 0, busy: state & 8 != 0)
    let enabled = state == 0
    #expect((commands.shortcut("0") != nil) == enabled)
    #expect((commands.shortcut(.delete) != nil) == enabled)
    #expect((commands.shortcut("z", modifiers: .command) != nil) == enabled)
    #expect((commands.shortcut("z", modifiers: [.command, .shift]) != nil) == enabled)
  }
}

@Test func editorUndoRestoresMaskAboveLaterText() {
  var history = MarkHistory()
  let size = CGSize(width: 160, height: 120)
  let point = CGPoint(x: 24, y: 15)
  let mask = Mark(ink: .redact, points: [.zero, CGPoint(x: 0.5, y: 0.5)])
  let text = Mark(ink: .label, points: [CGPoint(x: 0.1, y: 0.1)], caption: "Example")
  history.change { $0 = [mask, text] }
  #expect(history.selection(at: point, size: size, tolerance: 2) == 0)
  history.change { $0[0] = mask.shifted(CGSize(width: 80, height: 0), size: size) }
  #expect(history.selection(at: point, size: size, tolerance: 2) == 1)
  history.undo()
  #expect(history.selection(at: point, size: size, tolerance: 2) == 0)
  history.redo()
  #expect(history.selection(at: point, size: size, tolerance: 2) == 1)
}

@Test func editorHistoryKeepsRedoOnNormalizedNoOpAndCapsAt100() {
  var history = MarkHistory()
  history.change { $0.append(Mark(ink: .number, points: [.zero])) }
  history.change { $0[0].weight = 2 }
  history.undo()
  history.change { $0[0].caption = "ignored" }
  #expect(history.canRedo)
  history.redo()
  #expect(history.marks[0].weight == 2)
  for n in 3...105 { history.change { $0[0].weight = CGFloat(n) } }
  for _ in 0..<101 { history.undo() }
  #expect(!history.canUndo)
  #expect(history.marks[0].weight == 5)
  for _ in 0..<101 { history.redo() }
  #expect(!history.canRedo)
  #expect(history.marks[0].weight == 105)
}
