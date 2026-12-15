import CoreGraphics
import Foundation
import Testing

@testable import Qiqiao

@Test func cycleAppearanceRoundTripsAndRepairsInvalidPreferencesIndependently() throws {
  let suite = "test.cycle.appearance." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  #expect(CycleAppearance.load(defaults) == CycleAppearance())
  for style in CycleStyle.allCases {
    for size in CycleSize.allCases {
      for appsOnly in [false, true] {
        let value = CycleAppearance(style: style, size: size, appsOnly: appsOnly)
        value.save(defaults)
        #expect(CycleAppearance.load(defaults) == value)
      }
    }
  }
  defaults.set("unknown", forKey: "windowCycle.style.v1")
  defaults.set("compact", forKey: "windowCycle.size.v1")
  for invalid in [1, "true", 1.0] as [Any] {
    defaults.removeObject(forKey: "windowCycle.appsOnly.v1")
    defaults.set(invalid, forKey: "windowCycle.appsOnly.v1")
    #expect(CycleAppearance.load(defaults) == CycleAppearance(size: .compact))
    let repaired = CycleAppearance(size: .compact, appsOnly: true)
    repaired.save(defaults)
    #expect(CycleAppearance.load(defaults) == repaired)
  }
  defaults.set("icon", forKey: "windowCycle.style.v1")
  defaults.set(["large"], forKey: "windowCycle.size.v1")
  #expect(CycleAppearance.load(defaults) == CycleAppearance(style: .icon, appsOnly: true))
}

@Test func cycleLayoutFitsNamedIconsAndPreviewCards() {
  let room = CGSize(width: 1920, height: 1080)
  let layout = CycleLayout(appearance: CycleAppearance(), available: room)
  #expect(layout.size == CGSize(width: 500, height: 284))
  #expect(layout.capacity == 5 && layout.rowHeight == 38)
  #expect(layout.iconSize == 30 && layout.fontSize == 13)
  let cards = CycleLayout(appearance: CycleAppearance(), available: room, previews: true)
  #expect(cards.cards && cards.capacity == 5 && cards.size == CGSize(width: 956, height: 226))
  #expect(!CycleLayout(appearance: CycleAppearance(), available: CGSize(width: 320, height: 200), previews: true).cards)
  let icons = CycleLayout(appearance: CycleAppearance(style: .icon), available: room)
  #expect(icons.size == CGSize(width: 768, height: 170))
  #expect(icons.capacity == 7 && icons.rowHeight == 100 && icons.iconSize == 60)
}

@Test func cycleLayoutsFitByWholeRowsOrSquareTiles() {
  for style in CycleStyle.allCases {
    for size in CycleSize.allCases {
      let appearance = CycleAppearance(style: style, size: size)
      for width: CGFloat in [132, 308, 350, 420, 620, 1920] {
        for height: CGFloat in [100, 144, 200, 280, 400, 1200] {
          let layout = CycleLayout(
            appearance: appearance, available: CGSize(width: width, height: height))
          #expect(layout.size.width <= width && layout.size.height <= height)
          #expect(
            layout.rowHeight > 0 && layout.iconSize > 0 && layout.iconSize <= layout.rowHeight)
          #expect(layout.capacity >= 1)
          let span = CGFloat(layout.capacity) * (layout.rowHeight + 6) - 6
          if style == .icon {
            #expect(CGFloat(layout.capacity) * layout.iconSize + CGFloat(layout.capacity - 1) * 6 + 32 <= width)
            #expect(layout.size.height == 70 + layout.rowHeight)
          } else {
            #expect(layout.size.height == 70 + span)
          }
        }
      }
    }
  }
}

@Test func cycleLayoutHandlesTransientInvalidDisplayBounds() {
  for style in CycleStyle.allCases {
    for edge: CGFloat in [.nan, .infinity, -.infinity, .greatestFiniteMagnitude, 0, 0.25, -1] {
      let layout = CycleLayout(
        appearance: CycleAppearance(style: style), available: CGSize(width: edge, height: edge))
      #expect(layout.capacity >= 1 && layout.capacity <= 7)
      #expect(layout.size.width.isFinite && layout.size.height.isFinite)
      #expect(layout.size.width >= 0 && layout.size.height >= 0)
      #expect(layout.rowHeight >= 0 && layout.iconSize >= 0)
    }
  }
}
