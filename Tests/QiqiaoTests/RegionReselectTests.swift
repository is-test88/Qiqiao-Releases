import AppKit
import Testing

@testable import Qiqiao

private let reselectScreen = ShotDisplay(
  id: 21, frame: CGRect(x: -800, y: 100, width: 800, height: 500),
  quartz: CGRect(x: -800, y: -100, width: 800, height: 500), scale: 2)
private let originalSelection = CGRect(x: 24.5, y: 80, width: 200.5, height: 120.5)

// Local view only. No screen access or events sent to the system.
@MainActor private func reselectKey(_ code: UInt16, _ text: String = "", in view: RegionView) throws
{
  let event = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
      context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false,
      keyCode: code))
  view.keyDown(with: event)
}

@MainActor @Test func reselectStartsEditableAndCannotSwitchToWindowPicker() throws {
  let area = try ShotArea(originalSelection, on: reselectScreen)
  let view = RegionView(frame: CGRect(origin: .zero, size: reselectScreen.frame.size))
  var results = [CGRect]()
  var picked = false
  view.selected = { results.append($0) }
  view.configureCapture(
    on: reselectScreen, previous: area, options: ShotOptions(preset: .hd), reselect: true
  ) { picked = true }
  #expect(view.rect == originalSelection && view.fixedPixels == nil && view.acceptsFirstResponder)
  #expect(view.selectionHint.contains("R 恢复原选区") && !view.selectionHint.contains("空格"))
  #expect(view.selectionHint.contains("Esc 返回编辑"))
  try reselectKey(49, " ", in: view)
  try reselectKey(124, in: view)
  #expect(!picked && results.isEmpty && view.rect == originalSelection.offsetBy(dx: 0.5, dy: 0))
  try reselectKey(15, "r", in: view)
  #expect(view.rect == originalSelection)
  let start = CGPoint(x: originalSelection.maxX, y: originalSelection.midY)
  let end = CGPoint(x: start.x + 11.5, y: start.y)
  func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
    try #require(
      NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
  }
  view.mouseDown(with: try mouse(.leftMouseDown, start))
  view.mouseUp(with: try mouse(.leftMouseUp, end))
  #expect(view.rect.width == originalSelection.width + 11.5 && results.isEmpty)
  try reselectKey(36, in: view)
  #expect(results == [view.rect])
}

@MainActor @Test func reselectNeverReusesOtherDisplaysAndEscCancels() throws {
  let area = try ShotArea(originalSelection, on: reselectScreen)
  let other = ShotDisplay(
    id: 22, frame: reselectScreen.frame, quartz: reselectScreen.quartz, scale: 2)
  let first = RegionView(frame: CGRect(origin: .zero, size: reselectScreen.frame.size))
  let second = RegionView(frame: first.frame)
  let options = ShotOptions(preset: .square)
  first.configureCapture(on: reselectScreen, previous: area, options: options, reselect: true) {}
  second.configureCapture(on: other, previous: area, options: options, reselect: true) {}
  var cancelled = 0
  var confirmed = 0
  second.cancelled = { cancelled += 1 }
  second.selected = { _ in confirmed += 1 }
  second.beganSelection = { first.rect = .zero }
  try reselectKey(15, "r", in: second)
  try reselectKey(36, in: second)
  #expect(first.rect == originalSelection && second.rect.isEmpty && second.fixedPixels == nil)
  #expect(!second.selectionHint.contains("R 恢复") && !second.selectionHint.contains("确认"))
  try reselectKey(3, "f", in: second)
  #expect(first.rect.isEmpty && second.rect == second.bounds)
  #expect(second.selectionHint.contains("调整边缘"))
  try reselectKey(53, in: second)
  #expect(cancelled == 1 && confirmed == 0)
}

@MainActor @Test func ordinaryRegionStillUsesPresetAndOffersSpaceForWindowPicker() throws {
  let area = try ShotArea(originalSelection, on: reselectScreen)
  let view = RegionView(frame: CGRect(origin: .zero, size: reselectScreen.frame.size))
  let options = ShotOptions(preset: .square)
  var picked = false
  view.configureCapture(on: reselectScreen, previous: area, options: options, reselect: false) {
    picked = true
  }
  #expect(view.rect.isEmpty && view.fixedPixels == options.preset.pixels)
  #expect(view.selectionHint.contains("空格选窗口") && view.selectionHint.contains("Esc 取消"))
  try reselectKey(49, " ", in: view)
  #expect(picked)
}
