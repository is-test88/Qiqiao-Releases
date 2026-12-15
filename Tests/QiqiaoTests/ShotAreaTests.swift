import AppKit
import Testing

@testable import Qiqiao

private let secondary = ShotDisplay(
  id: 12, frame: CGRect(x: -1440, y: 300, width: 1440, height: 900),
  quartz: CGRect(x: -1440, y: -120, width: 1440, height: 900), scale: 2)

@Test func oddRetinaEdgesAndLastPixel() throws {
  for rect in [
    CGRect(x: 1.5, y: 2.5, width: 77.5, height: 81.5),
    CGRect(x: 1439.5, y: 899.5, width: 0.5, height: 0.5),
    CGRect(x: 1439.5, y: 0, width: 0.5, height: 0.5),
  ] {
    let sample = try ShotArea(rect, on: secondary)
    #expect(sample.geometry.width == Int(rect.width * 2))
    #expect(sample.geometry.height == Int(rect.height * 2))
    #expect(sample.geometry.source.minY == 900 - rect.maxY)
    #expect(sample.previous(on: secondary) == rect)
  }
}

@Test func previousAreaRequiresSameDisplayAndScale() throws {
  let area = try ShotArea(CGRect(x: 60, y: 10, width: 100, height: 70), on: secondary)
  let s = secondary
  for screen in [
    ShotDisplay(id: 13, frame: s.frame, quartz: s.quartz, scale: s.scale),
    ShotDisplay(id: 12, frame: s.frame, quartz: s.quartz, scale: 1),
    ShotDisplay(id: 12, frame: s.frame.offsetBy(dx: -1, dy: 0), quartz: s.quartz, scale: 2),
    ShotDisplay(id: 12, frame: s.frame, quartz: s.quartz.offsetBy(dx: 0, dy: 100), scale: 2),
  ] { #expect(area.previous(on: screen) == nil) }
}

@Test func windowSnapUsesQuartzCoordinatesAndPreservesOrder() {
  let rows = [
    CGRect(x: -50, y: -140, width: 120, height: 120),
    CGRect(x: -1440, y: 700, width: 190, height: 200),
    CGRect(x: 0, y: 0, width: 210, height: 100),
    CGRect(x: -10, y: 0, width: 110, height: 200),
  ].map { WindowSurface(number: 1, pid: 1, bounds: $0) }
  #expect(
    secondary.candidates(rows) == [
      CGRect(x: 1390, y: 800, width: 50, height: 100),
      CGRect(x: 0, y: 0, width: 190, height: 80),
    ])
}

@Test func captureShortcutIsOptIn() {
  #expect(QuickAction.area.suggestion.label == "⌥A")
  #expect(QuickAction.area.suggestion.flags != nil)
  #expect(QuickAction.panel.suggestion.label == "⌥⌘K")
  #expect(ShotOptions().delay == 0 && !ShotOptions().shadow && !ShotOptions().windowShadow)
}

@MainActor @Test func shotPresentationRestoresOnceAfterCaptureAndEditorBothFinish() {
  let model = Model()
  var restores = 0
  #expect(!model.preserveWorkspaceAppearance)
  model.busy = true
  model.preserveWorkspaceAppearance = true
  model.restoreAfterShot = { restores += 1 }
  model.busy = false
  #expect(!model.preserveWorkspaceAppearance)
  #expect(restores == 1)
  model.busy = true
  model.restoreAfterShot = { restores += 1 }
  model.preserveWorkspaceAppearance = true
  model.editing = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
  model.busy = false
  #expect(!model.preserveWorkspaceAppearance)
  #expect(restores == 1)
  model.editing = nil
  #expect(restores == 2)
  model.busy = true
  model.busy = false
  #expect(restores == 2)
}
