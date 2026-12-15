import AppKit
import Testing

@testable import Qiqiao

@Test func dragSessionBindsOnePublicationAndExpires() {
  var drag = ShelfDragSession(baseline: 17, page: UUID(), start: 2)
  #expect(drag.step(revision: 17, time: 2, pressed: true, eligible: true) == .wait)
  #expect(drag.step(revision: 18, time: 2.1, pressed: true, eligible: true) == .inspect)
  // Do not repeatedly query a rejected clipboard while the mouse keeps moving.
  #expect(drag.step(revision: 18, time: 2.2, pressed: true, eligible: true) == .wait)
  #expect(drag.step(revision: 19, time: 2.3, pressed: true, eligible: true) == .inspect)
  drag.validate(18)
  #expect(drag.accepted == nil)
  drag.validate(19)
  #expect(drag.step(revision: 19, time: 2.4, pressed: true, eligible: true) == .sample)
  drag.didOffer()
  #expect(drag.step(revision: 19, time: 2.5, pressed: true, eligible: true) == .wait)
  #expect(drag.step(revision: 20, time: 2.6, pressed: true, eligible: true) == .finish)
  #expect(drag.step(revision: 19, time: 2.7, pressed: true, eligible: true) == .finish)
}

@Test func dragSessionRejectsReleaseConflictAndTimeout() {
  for (time, pressed, eligible) in [
    (0.0, true, true), (122, true, true), (3, false, true), (3, true, false),
  ] {
    var drag = ShelfDragSession(baseline: 0, page: UUID(), start: 2)
    #expect(drag.step(revision: 1, time: time, pressed: pressed, eligible: eligible) == .finish)
    #expect(drag.step(revision: 2, time: 4, pressed: true, eligible: true) == .finish)
  }
}

@Test func shelfCornersRequireContinuousDwellOnOneScreen() {
  let frame = CGRect(x: -1600, y: -120, width: 1600, height: 900)
  let points = [
    CGPoint(x: -1590, y: 770), CGPoint(x: -10, y: 770),
    CGPoint(x: -1590, y: -110), CGPoint(x: -10, y: -110),
  ]
  for (i, point) in points.enumerated() {
    var detector = ShelfCorner()
    let corner = i + 1
    func check(_ time: Double, _ p: CGPoint, in screen: CGRect) -> Bool {
      detector.sample(p, screen: screen, corner: corner, time: time)
    }
    #expect(!check(0, point, in: frame))
    #expect(!check(0.1, point, in: frame))
    #expect(!check(0.17, points[(i + 1) % 4], in: frame))
    #expect(!check(0.2, point, in: frame))
    #expect(!check(0.3, point, in: frame))
    #expect(check(0.4, point, in: frame))
    #expect(!check(0.5, point, in: frame.offsetBy(dx: 1, dy: 0)))
    #expect(!check(1, point, in: frame))
    let disabled = detector.sample(point, screen: frame, corner: 0, time: 1.1)
    #expect(!disabled)
  }
}

@Test @MainActor func dragGateAllowsSupportedContentButRejectsStaleAndSensitiveTypes() {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  func file() -> NSPasteboardItem {
    let item = NSPasteboardItem()
    item.setString("file:///synthetic/a", forType: .fileURL)
    return item
  }
  let text = NSPasteboardItem()
  text.setString("text", forType: .string)
  let protected = file()
  protected.setString("hidden", forType: .init("org.nspasteboard.ConcealedType"))
  for (items, accepts) in [
    ([file()], true), ([file(), file()], true), ([file(), text], true),
    ([protected], false),
  ] {
    let baseline = board.changeCount
    board.clearContents()
    #expect(board.writeObjects(items))
    let current = board.changeCount
    #expect(!ShelfDragGate.accepts(board, since: current))
    #expect(ShelfDragGate.accepts(board, since: baseline) == accepts)
    #expect(board.changeCount == current)
  }
}

@Test @MainActor func dragIntentSeparatesSwitcherModifiersDisplaysAndMaxY() throws {
  let suite = "local.qiqiao.dragtest." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let settings = ShelfTriggerSettings(defaults: defaults)
  settings.shift = true
  settings.corner = 2
  let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
  let second = main.offsetBy(dx: -1440, dy: 0)
  var intent = ShelfDragIntent()
  let center = CGPoint(x: 100, y: 200)
  func sample(_ time: Double, _ flags: NSEvent.ModifierFlags, _ point: CGPoint) -> Bool {
    intent.sample(
      point: point, frames: [main, second], modifiers: flags,
      time: time, settings: settings)
  }
  #expect(!sample(0.0, .shift, center))
  #expect(!sample(0.09, [.shift, .option], center))
  #expect(!sample(0.15, .shift, center))
  #expect(!sample(0.25, .shift, center))
  let other = CGPoint(x: -1, y: 200)
  #expect(!sample(0.28, .shift, other))
  #expect(!sample(0.35, .shift, other))
  #expect(sample(0.42, .shift, other))
  let top = CGPoint(x: main.maxX - 1, y: main.maxY)
  #expect(!sample(0.50, [], top))
  #expect(!sample(0.60, [], top))
  #expect(sample(0.70, [], top))
}
