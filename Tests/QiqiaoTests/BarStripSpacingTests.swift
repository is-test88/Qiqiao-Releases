import Foundation
import Testing

@testable import Qiqiao

@Test func stripSpacingChangesOnlyGapsAndKeepsDefaultCardSize() {
  let choices = BarStripSpacing.allCases
  #expect(choices.map(\.title) == ["紧凑", "标准", "宽松"])
  #expect(choices.map(\.gap) == [2, 6, 12])
  #expect(choices.map { $0.width(capacity: .max) } == [444, 472, 514])
  #expect(choices.map { $0.width(capacity: .min) } == [294, 310, 334])
  for spacing in choices {
    for count in 6...8 {
      let width = spacing.width(capacity: count)
      #expect(width - spacing.width(capacity: count - 1) == 48 + spacing.gap)
      #expect(spacing.capacity(available: width + 16) == count)
      #expect(spacing.capacity(available: width + 15.5) == count - 1)
    }
    #expect(spacing.capacity(available: .greatestFiniteMagnitude) == 8)
    #expect(spacing.capacity(available: .nan) == 5)
    #expect(spacing.capacity(available: -1) == 5)
  }
}

@Test func stripSpacingClampsWindowToVisibleScreenAndPreservesAnchor() {
  let screen = CGRect(x: -1200, y: -900, width: 1200, height: 800)
  let standard = BarStripSpacing.standard
  let first = standard.frame(in: screen, centerX: -600, top: screen.maxY)
  #expect(first == CGRect(x: -836, y: -232, width: 472, height: 124))
  for spacing in BarStripSpacing.allCases {
    let moved = spacing.frame(in: screen, centerX: first.midX, top: -450)
    #expect(moved.midX == first.midX && moved.maxY == -450)
    let left = spacing.frame(in: screen, centerX: -2300, top: -1000)
    #expect(left.minX == -1192 && left.minY == -892)
    let right = spacing.frame(in: screen, centerX: 500, top: 400)
    #expect(right.maxX == -8 && right.maxY == -108)
    let fallback = spacing.frame(in: screen, centerX: .nan, top: .infinity)
    #expect(fallback.midX == screen.midX && fallback.maxY == -108)
  }
}

@Test func stripSpacingFitsNarrowScreenAndBoundsUndersizedWindows() {
  let screen = CGRect(x: 100, y: 50, width: 488, height: 140)
  let relaxed = BarStripSpacing.relaxed
  #expect(relaxed.capacity(available: screen.width) == 7)
  let frame = relaxed.frame(in: screen, centerX: 0, top: 0)
  #expect(frame == CGRect(x: 108, y: 58, width: 454, height: 124))
  let tiny = CGRect(x: -200, y: 20, width: 240, height: 100)
  #expect(relaxed.frame(in: tiny, centerX: 0, top: 0) == tiny.insetBy(dx: 8, dy: 8))
  #expect(relaxed.frame(in: .zero, centerX: 0, top: 0) == .zero)
}

@Test func stripSpacingPersistsOnlyNonstandardChoicesAndLeavesUnknownValuesUntouched() throws {
  let suite = "StripSpacingTests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let key = "bar.strip.spacing.v1"
  #expect(BarStripSpacing(defaults: defaults) == .standard)
  for spacing in [BarStripSpacing.compact, .relaxed] {
    spacing.save(defaults)
    #expect(defaults.string(forKey: key) == spacing.rawValue)
    #expect(BarStripSpacing(defaults: defaults) == spacing)
  }
  defaults.set("future", forKey: key)
  #expect(BarStripSpacing(defaults: defaults) == .standard)
  #expect(defaults.string(forKey: key) == "future")
  defaults.set(42, forKey: key)
  #expect(BarStripSpacing(defaults: defaults) == .standard)
  #expect(defaults.integer(forKey: key) == 42)
  BarStripSpacing.standard.save(defaults)
  #expect(defaults.object(forKey: key) == nil)
}

@Test func collapsedRibbonExpandsDownFromTheSameScreenEdge() {
  let frame = CGRect(x: -1440, y: 80, width: 1440, height: 820)
  for gap in BarStripSpacing.allCases {
    let normal = gap.frame(in: frame, centerX: -2, top: frame.maxY, height: 42, preferredWidth: 366, ribbon: true)
    let hover = gap.frame(in: frame, centerX: normal.midX, top: normal.maxY, height: 66, preferredWidth: 366, ribbon: true)
    #expect(frame.contains(hover))
    #expect(normal.maxY == frame.maxY - 2)
    #expect(hover.maxY == normal.maxY && hover.minX == normal.minX)
    #expect(hover.minY == normal.minY - 24)
  }
}
