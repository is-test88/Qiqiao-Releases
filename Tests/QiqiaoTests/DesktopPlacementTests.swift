import Foundation
import Testing

@testable import Qiqiao

private let frame = CGRect(x: -900, y: 45, width: 600, height: 390)

private func sample(
  _ number: UInt32, _ pid: pid_t, _ visible: Bool?, _ bounds: CGRect = frame
) -> DesktopSnapshot.Entry {
  .init(surface: WindowSurface(number: number, pid: pid, bounds: bounds), onScreen: visible)
}

private func window(_ pid: pid_t, _ bounds: CGRect? = frame) -> Target {
  Target(pid: pid, name: "应用", detail: "同名文稿", appOnly: false, bundle: "test.app", bounds: bounds)
}

@Test func desktopPlacementSummarizesOnlyOwnedVisiblePagesInSourceOrder() {
  let snapshot = DesktopSnapshot(entries: [
    sample(9, 1, nil), sample(8, 1, true), sample(7, 2, false), sample(6, 1, false),
    sample(5, 3, false), sample(4, 2, false), sample(3, 3, nil), sample(2, 1, true),
    sample(1, 0, true),
  ])
  let apps = [1, 2, 3, 4, 0].map {
    Target(pid: pid_t($0), name: "同名", detail: "旧状态", appOnly: true,
      surfaces: [sample(10, 99, true).surface])
  }
  let rows = snapshot.annotate(apps)
  #expect(rows.map(\.id) == apps.map(\.id))
  #expect(rows.map(\.placement) == [.onScreen, .offScreen, .unknown, .unknown, .unknown])
  #expect(rows[0].surfaces.map(\.number) == [8, 2])
  #expect(rows[0].detail == "2 个可见窗口")
  #expect(rows[1].detail == "仅屏外 · 2 个窗口")
  #expect(rows.dropFirst().allSatisfy { $0.surfaces.isEmpty })
  #expect(rows.dropFirst(2).allSatisfy { $0.detail.contains("未确认") })
  let cleared = DesktopSnapshot(entries: []).annotate(rows)
  #expect(cleared.allSatisfy { $0.placement == .unknown && $0.surfaces.isEmpty })
}

@Test func desktopPlacementRequiresProcessAndOnePointGeometryWithoutChangingActionIdentity() {
  let snapshot = DesktopSnapshot(entries: [
    sample(1, 1, false), sample(2, 2, true), sample(3, 3, nil), sample(4, 4, true),
    sample(5, 5, true),
  ])
  let close = CGRect(x: -899, y: 44, width: 601, height: 389)
  let original = [
    window(1, close), window(2), window(3), window(4, nil),
    window(5, frame.offsetBy(dx: 1.01, dy: 0)), window(6),
  ]
  let rows = snapshot.annotate(original)
  #expect(rows.map(\.placement) == [.offScreen, .onScreen, .unknown, .unknown, .unknown, .unknown])
  #expect(rows.map(\.id) == original.map(\.id))
  #expect(rows.map(\.detail) == original.map(\.detail))
  #expect(rows.map(\.bounds) == original.map(\.bounds))
  #expect(rows.map(\.pid) == original.map(\.pid))
  #expect(rows.allSatisfy { $0.surfaces.isEmpty && !$0.appOnly })
  #expect(DesktopSnapshot(entries: []).annotate(rows).allSatisfy { $0.placement == .unknown })
}

@Test func desktopPlacementRejectsAmbiguityInBothDirectionsIncludingPartialMatches() {
  let shifted = frame.offsetBy(dx: 2, dy: 0)
  let snapshot = DesktopSnapshot(entries: [
    sample(1, 1, true), sample(2, 1, true), sample(3, 2, false),
    sample(4, 3, true), sample(5, 3, nil, shifted),
  ])
  let rows = snapshot.annotate([
    window(1), window(2), window(2), window(3), window(3, frame.offsetBy(dx: 1, dy: 0)),
  ])
  #expect(rows.allSatisfy { $0.placement == .unknown })
}

@Test func desktopPlacementRejectsInvalidOrReusedSurfaceNumbersAndBadFrames() {
  let snapshot = DesktopSnapshot(entries: [
    sample(1, 1, true), sample(1, 2, false), sample(0, 3, true),
    sample(4, 4, false, .null), sample(5, 5, true), sample(6, -1, true),
  ])
  let rows = snapshot.annotate([
    window(1), window(2), window(3), window(4), window(5, .infinite), window(-1),
    Target(pid: 1, name: "示例", detail: "", appOnly: true),
  ])
  #expect(rows.allSatisfy { $0.placement == .unknown && $0.surfaces.isEmpty })
}

@Test func desktopPlacementDoesNotAssignTwoFramesToOneHandle() {
  let original = window(1)
  var moved = original
  let shifted = frame.offsetBy(dx: 30, dy: 0)
  moved.bounds = shifted
  let snapshot = DesktopSnapshot(entries: [sample(1, 1, true), sample(2, 1, false, shifted)])
  let rows = snapshot.annotate([original, moved])
  #expect(rows.allSatisfy { $0.placement == .unknown })
}
