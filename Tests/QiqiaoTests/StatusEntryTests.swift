import AppKit
import Testing
@testable import Qiqiao

@Test func statusEntryAcceptsHiddenBarButRejectsNotchAndDetachedMonitor() {
  let screen = CGRect(x: -1000, y: 0, width: 1000, height: 800)
  let left = CGRect(x: -1000, y: 770, width: 440, height: 30)
  let right = CGRect(x: -440, y: 770, width: 440, height: 30)
  func fits(_ x: CGFloat, _ y: CGFloat = 775) -> Bool {
    StatusEntry.fits(CGRect(x: x, y: y, width: 24, height: 25), screen: screen, left: left, right: right)
  }
  #expect(fits(-584))
  #expect(!fits(-583))
  #expect(!fits(-441))
  #expect(fits(-440, 805))
  #expect(!fits(50))
  #expect(!fits(.nan))
  #expect(!StatusEntry.fits(.zero, screen: screen, left: nil, right: nil))
  #expect(StatusEntry.fits(left, screen: screen, left: nil, right: nil))
}

@MainActor @Test func startupReopenDefersOnceAndSettingsLeaveCleanly() throws {
  let suite = "test.startup.routing." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let model = Model(menuDefaults: defaults)
  model.busy = true
  var count = 0
  model.whenReady = { count += 1 }
  model.busy = true
  #expect(count == 0)
  model.busy = false
  model.busy = true
  model.busy = false
  #expect(count == 1 && model.whenReady == nil)
  model.query = "登录"
  model.openStartup()
  #expect(model.settings && model.editingStartup && model.query.isEmpty)
  model.select(.mouse)
  #expect(!model.settings && !model.editingStartup)
}

@Test func menuExpansionOnlyMovesOurBoundaryPastRightmostOrdinaryItem() {
  let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
  let anchor = CGRect(x: 1425, y: 3, width: 24, height: 24)
  func frame(_ x: CGFloat) -> CGRect { CGRect(x: x, y: 3, width: 36, height: 24) }
  let left = frame(1382)
  let inserted = frame(1451)
  let next = frame(1491)
  let reading = BarBoundary.read(anchor: anchor, items: [(2, next), (1, inserted), (3, left)],
    expected: [1, 2, 3], screen: screen)
  guard case .misplaced(let plan) = reading else { Issue.record("missing correction"); return }
  #expect(plan.neighbor == 2)
  #expect(anchor.contains(plan.start) && next.contains(plan.end))
  #expect(BarBoundary.read(anchor: anchor, items: [(3, left), (1, frame(1921)), (4, .zero),
    (5, next.offsetBy(dx: 0, dy: 90))], expected: [1, 3, 4, 5], screen: screen) == .pending)
  #expect(BarBoundary.read(anchor: frame(1530), items: [(2, next), (1, inserted)],
    expected: [1, 2], screen: screen) == .aligned)
  #expect(BarBoundary.read(anchor: anchor, items: [(3, left), (1, inserted)],
    expected: [3], screen: screen) == .aligned)
  #expect(BarBoundary.read(anchor: anchor, items: [(3, left)], expected: [3, 4], screen: screen) == .pending)
}

@Test func boundaryWaitsForLateItemsAndRevalidatesWithoutDraggingTwice() {
  var check = BoundaryCheck()
  let a = BarBoundary(start: .zero, end: CGPoint(x: 50, y: 0), neighbor: 1)
  let b = BarBoundary(start: .zero, end: CGPoint(x: 70, y: 0), neighbor: 2)
  let readings: [BarBoundary.Reading] = [.pending, .pending, .misplaced(a), .pending,
    .misplaced(a), .misplaced(b), .misplaced(b), .misplaced(b), .aligned]
  #expect(readings.map { check.observe($0) } ==
    [.wait, .wait, .wait, .wait, .wait, .wait, .move(b), .wait, .finish])
  var stuck = BoundaryCheck()
  #expect((0..<4).map { _ in stuck.observe(.misplaced(a)) } == [.wait, .move(a), .wait, .unresolved])
}

@Test func boundaryChecksAreBoundedWhenUnavailableOrAlreadyAligned() {
  var missing = BoundaryCheck()
  #expect((0..<6).map { _ in missing.observe(.pending) } == [.wait, .wait, .wait, .wait, .wait, .finish])
  var ready = BoundaryCheck()
  #expect(ready.observe(.aligned) == .wait)
  #expect(ready.observe(.aligned) == .finish)
}
