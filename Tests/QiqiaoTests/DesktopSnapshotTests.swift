import CoreGraphics
import Foundation
import Testing

@testable import Qiqiao

private typealias SnapshotRow = [String: Any]
private let sampleFrame = CGRect(x: -840, y: -40, width: 420, height: 300)

private func snapshotRow(
  _ number: CGWindowID, pid: pid_t = 51, layer: Int = 0, frame: CGRect = sampleFrame,
  flag: Any? = nil
) -> SnapshotRow {
  var row: SnapshotRow = [
    kCGWindowNumber as String: number, kCGWindowOwnerPID as String: pid,
    kCGWindowLayer as String: layer, kCGWindowBounds as String: frame.dictionaryRepresentation,
  ]
  row[kCGWindowIsOnscreen as String] = flag
  return row
}

@Test func desktopSnapshotRequiresCFBooleanAndPreservesOrder() {
  let rows = [
    snapshotRow(10, flag: false), snapshotRow(8, flag: true), snapshotRow(9),
    snapshotRow(1, flag: NSNumber(value: 1)), snapshotRow(2, flag: NSNumber(value: 0)),
    snapshotRow(4, flag: "true"), snapshotRow(7, flag: NSNull()),
  ]
  let result = DesktopSnapshot.parse(rows, owners: [51])
  #expect(result.entries.map(\.surface.number) == [10, 8, 9, 1, 2, 4, 7])
  #expect(result.entries.map(\.onScreen) == [false, true, nil, nil, nil, nil, nil])
  #expect(result.entries.allSatisfy { $0.surface.bounds == sampleFrame })
  #expect(DesktopSnapshot.parse(rows, owners: []).entries.isEmpty)
}

@Test func desktopSnapshotFiltersOwnersLayersAndInvalidGeometry() {
  var booleanID = snapshotRow(11)
  booleanID[kCGWindowNumber as String] = true
  var booleanLayer = snapshotRow(12)
  booleanLayer[kCGWindowLayer as String] = false
  let rows = [
    snapshotRow(0), snapshotRow(2, pid: 0), snapshotRow(3, pid: -1), snapshotRow(4, pid: 52),
    snapshotRow(5, layer: -1), snapshotRow(6, layer: 1), snapshotRow(7, frame: .zero),
    snapshotRow(8, frame: CGRect(x: 0, y: 0, width: -50, height: 200)),
    snapshotRow(9, frame: CGRect(x: CGFloat.nan, y: 0, width: 50, height: 200)),
    snapshotRow(10, frame: CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 200)),
    booleanID, booleanLayer, [:], snapshotRow(13),
  ]
  let result = DesktopSnapshot.parse(rows, owners: [0, -1, 51])
  #expect(result.entries.map(\.surface.number) == [13])
}

@Test func desktopSnapshotInfersOnlyStableMissingFlags() {
  let rows = [
    snapshotRow(10), snapshotRow(11), snapshotRow(12, flag: true),
    snapshotRow(13, flag: false), snapshotRow(14, flag: 1), snapshotRow(15, pid: 87),
  ]
  let visible = [snapshotRow(10, flag: true), snapshotRow(12), snapshotRow(14), snapshotRow(15, pid: 87)]
  let result = DesktopSnapshot.merge(rows, before: visible, after: Array(visible.reversed()), owners: [51])
  #expect(result.entries.map(\.surface.number) == [10, 11, 12, 13, 14])
  #expect(result.entries.map(\.onScreen) == [true, false, true, false, nil])
}

@Test func desktopSnapshotNeedsAStableReferenceForAbsence() {
  let target = snapshotRow(1)
  let reference = snapshotRow(9, pid: 82)
  func inferred(_ before: [SnapshotRow]?, _ after: [SnapshotRow]?) -> Bool? {
    let snapshot = DesktopSnapshot.merge([target], before: before, after: after, owners: [51])
    return snapshot.entries.first?.onScreen
  }
  #expect(inferred([reference], [reference]) == false)
  #expect(inferred([], []) == nil)
  #expect(inferred([reference], nil) == nil)
  #expect(inferred(nil, [reference]) == nil)
  #expect(inferred([reference], []) == nil)
  #expect(inferred([reference], [snapshotRow(9, pid: 83)]) == nil)
  #expect(inferred([reference], [snapshotRow(8, pid: 82)]) == nil)
  let shifted = sampleFrame.offsetBy(dx: 0.5, dy: 0)
  #expect(inferred([reference], [snapshotRow(9, pid: 82, frame: shifted)]) == nil)
  #expect(inferred([reference], [reference, reference]) == nil)
  #expect(inferred([reference], [reference, [:]]) == nil)
}

@Test func desktopSnapshotNeverInfersReusedMovingOrDuplicateWindows() {
  let target = snapshotRow(1)
  let anchor = snapshotRow(9, pid: 82)
  let moved = snapshotRow(1, frame: sampleFrame.offsetBy(dx: 1, dy: 0))
  let cases: [[SnapshotRow]] = [
    [], [moved], [snapshotRow(1, pid: 82)], [snapshotRow(1, layer: 3)],
    [snapshotRow(1, frame: .zero)], [target, target], [target, snapshotRow(1, pid: 82)],
    [snapshotRow(1, flag: false)], [snapshotRow(1, flag: 1)],
  ]
  for rows in cases {
    let result = DesktopSnapshot.merge(
      [target], before: [anchor, target], after: [anchor] + rows, owners: [51])
    #expect(result.entries == [.init(surface: WindowSurface(number: 1, pid: 51, bounds: sampleFrame), onScreen: nil)])
  }
  let shifted = DesktopSnapshot.merge([target], before: [moved], after: [moved], owners: [51])
  #expect(shifted.entries.first?.onScreen == nil)
  let repeated = DesktopSnapshot.merge(
    [snapshotRow(1, flag: true), target, snapshotRow(3), snapshotRow(3, pid: 82)],
    before: [anchor, target], after: [anchor, target], owners: [51])
  #expect(repeated.entries.map(\.onScreen) == [nil, nil, nil])
}

@Test func desktopSnapshotChecksExplicitFlagsAgainstBothVisibleSamples() {
  let visible = snapshotRow(1, flag: true)
  let absent = snapshotRow(2, flag: false)
  let anchor = snapshotRow(3, pid: 91)
  let moved = snapshotRow(1, frame: sampleFrame.offsetBy(dx: 0, dy: 1))
  let reused = snapshotRow(1, pid: 90)
  func flags(_ before: [SnapshotRow]?, _ after: [SnapshotRow]?) -> [Bool?] {
    DesktopSnapshot.merge([visible, absent], before: before, after: after, owners: [51])
      .entries.map(\.onScreen)
  }
  #expect(flags(nil, nil) == [true, false])
  #expect(flags([visible], [visible]) == [true, false])
  #expect(flags([anchor], [anchor]) == [nil, false])
  #expect(flags([], []) == [nil, false])
  #expect(flags([visible], [anchor]) == [nil, false])
  #expect(flags([anchor], [visible]) == [nil, false])
  #expect(flags([visible], [moved]) == [nil, false])
  #expect(flags([reused], [visible]) == [nil, false])
  #expect(flags([visible, visible], [visible]) == [nil, false])
  #expect(flags([visible, snapshotRow(2)], [visible]) == [true, nil])
  #expect(flags([visible], [visible, snapshotRow(2, pid: 90)]) == [true, nil])
  #expect(flags([visible, absent], [visible, absent]) == [true, nil])
}

@Test func desktopSnapshotChangingSiblingPreventsAppWideNegative() {
  let app = Target(pid: 51, name: "甲", detail: "", appOnly: true)
  let reference = snapshotRow(77, pid: 52)
  let first = snapshotRow(1, flag: false)
  let second = snapshotRow(2, flag: true)
  let scan = DesktopSnapshot.merge([first], before: [reference], after: [reference, second], owners: [51])
  #expect(scan.entries.count == 1)
  #expect(scan.entries.first?.onScreen == false)
  #expect(scan.annotate([app]).first?.placement == .unknown)
  #expect(scan.annotate([app]).first?.surfaces.isEmpty == true)
}
