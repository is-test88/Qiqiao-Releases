import CoreGraphics
import Darwin
import Testing

@testable import Qiqiao

private let choiceLeft = ShotDisplay(
  id: 8, frame: CGRect(x: -800, y: 100, width: 800, height: 600),
  quartz: CGRect(x: -800, y: -100, width: 800, height: 600), scale: 2)
private let choiceRight = ShotDisplay(
  id: 9, frame: CGRect(x: 0, y: 0, width: 1000, height: 600),
  quartz: CGRect(x: 0, y: 0, width: 1000, height: 600), scale: 1)

private func choiceSurface(_ id: CGWindowID, _ bounds: CGRect, pid: pid_t = 1) -> WindowSurface {
  WindowSurface(number: id, pid: pid, bounds: bounds)
}

@Test func windowChoiceClipsAcrossDisplaysWithoutSplittingIdentity() {
  let front = choiceSurface(91, CGRect(x: -50, y: -120, width: 150, height: 200))
  let back = choiceSurface(42, CGRect(x: -816, y: 484, width: 60, height: 200))
  let sliver = choiceSurface(19, CGRect(x: -15, y: 120, width: 60, height: 80))
  var choice = WindowShotChoice(windows: [front, back, sliver])
  let left = choice.targets(on: choiceLeft)
  let right = choice.targets(on: choiceRight)
  #expect(
    left == [
      choiceSurface(91, CGRect(x: 750, y: 420, width: 50, height: 180)),
      choiceSurface(42, CGRect(x: 0, y: 0, width: 44, height: 16)),
      choiceSurface(19, CGRect(x: 785, y: 300, width: 15, height: 80)),
    ])
  #expect(
    right == [
      choiceSurface(91, CGRect(x: 0, y: 520, width: 100, height: 80)),
      choiceSurface(19, CGRect(x: 0, y: 400, width: 45, height: 80)),
    ])
  choice.toggle(42)
  choice.toggle(19)
  choice.toggle(91)
  #expect(choice.ids == [42, 19, 91])
  #expect(choice.selected == [front, back, sliver])
  choice.toggle(right.first?.number ?? 0)
  #expect(choice.ids == [42, 19])
  choice.toggle(left.first?.number ?? 0)
  #expect(choice.selected == [front, back, sliver])
  choice.toggle(42)
  choice.toggle(42)
  #expect(choice.ids == [19, 91, 42])
}

@Test func windowChoiceRejectsInvalidGeometryOwnersAndDuplicateIDsBeforeSelection() {
  let rect = CGRect(x: 30, y: 30, width: 80, height: 60)
  let valid = choiceSurface(11, rect)
  var choice = WindowShotChoice(windows: [
    choiceSurface(0, rect), choiceSurface(1, rect, pid: getpid()),
    choiceSurface(2, rect, pid: 0), choiceSurface(3, rect, pid: -1),
    choiceSurface(4, rect), choiceSurface(4, .null, pid: 2),
    choiceSurface(5, .infinite),
    choiceSurface(6, CGRect(x: CGFloat.nan, y: 0, width: 50, height: 50)),
    choiceSurface(7, CGRect(x: 0, y: 0, width: -40, height: 50)),
    choiceSurface(8, CGRect(x: 0, y: 0, width: 60, height: 15)),
    choiceSurface(9, rect), choiceSurface(9, rect), valid,
  ])
  for id in CGWindowID(0)...12 { choice.toggle(id) }
  #expect(choice.ids == [11])
  #expect(choice.selected == [valid])
  #expect(
    choice.targets(on: choiceRight) == [
      choiceSurface(11, CGRect(x: 30, y: 510, width: 80, height: 60))
    ])
  let wrongSize = ShotDisplay(id: 9, frame: choiceLeft.frame, quartz: choiceRight.quartz, scale: 1)
  #expect(choice.targets(on: wrongSize).isEmpty)
}

@Test func windowChoiceRechecksOnePointSliverAgainstFullLiveStack() {
  let rect = CGRect(x: -1, y: 20, width: 100, height: 150)
  let window = choiceSurface(23, rect)
  let blocker = choiceSurface(32, CGRect(x: -1, y: 99, width: 1, height: 2))
  let choice = WindowShotChoice(windows: [blocker, window])
  #expect(
    choice.targets(on: choiceLeft) == [
      choiceSurface(23, CGRect(x: 799, y: 330, width: 1, height: 150))
    ])
  let point = CGPoint(x: 799.5, y: 400)
  #expect(choice.matches(23, at: point, on: choiceLeft, current: [window, blocker]))
  #expect(!choice.matches(23, at: point, on: choiceLeft, current: [blocker, window]))
  #expect(
    choice.matches(23, at: CGPoint(x: 799, y: 402), on: choiceLeft, current: [blocker, window]))
  #expect(!choice.matches(23, at: CGPoint(x: 800, y: 400), on: choiceLeft, current: [window]))
  #expect(!choice.matches(32, at: point, on: choiceLeft, current: [blocker]))
  for current in [
    [], [window, window], [choiceSurface(23, rect, pid: 2)], [choiceSurface(55, rect)],
    [choiceSurface(23, rect.offsetBy(dx: -1, dy: 0))],
    [choiceSurface(23, CGRect(x: -1, y: 20, width: 105, height: 150))],
  ] {
    #expect(!choice.matches(23, at: point, on: choiceLeft, current: current))
  }
}
