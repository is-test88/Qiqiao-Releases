import AppKit
import Testing
@testable import Qiqiao

@Test func barGlyphRejectsNormalWindowWrongPositionAndWideArea() {
  let item = CGRect(x: 330, y: 0, width: 28, height: 25)
  let level = Int(CGWindowLevelForKey(.statusWindow))
  #expect(BarGlyphs.matches(item, item, layer: level))
  #expect(!BarGlyphs.matches(item, item, layer: 0))
  #expect(!BarGlyphs.matches(item, item.offsetBy(dx: 28, dy: 0), layer: level))
  let bar = CGRect(x: 0, y: 0, width: 1440, height: 25)
  #expect(!BarGlyphs.matches(bar, bar, layer: level))
}

@Test func barGlyphPendingUsesOnlyBuiltInSymbolsAndFreshIDs() {
  let start = Date()
  var app = Target(pid: 5, name: "系统", detail: "", appOnly: true, bundle: "com.apple.menubaragent", launched: start)
  let icons = ["wifi", "clock"].map {
    Target(pid: app.pid, name: $0, detail: "旧目标", appOnly: false, bundle: app.bundle,
      launched: start, systemSymbol: $0)
  }
  var recovery = BarRecovery()
  _ = recovery.finish(rules: BarRules(), live: icons, running: [app])
  let pending = recovery.pending(rules: BarRules(), running: [app])
  let preview = recovery.arrangement(pending)
  #expect(preview.compactMap(\.systemSymbol) == ["wifi", "clock"])
  #expect(preview.allSatisfy { $0.appOnly && $0.detail != "旧目标" })
  #expect(Set(preview.map(\.id)).isDisjoint(with: icons.map(\.id)))
  app.launched = start.addingTimeInterval(1)
  #expect(recovery.arrangement([app]).first?.systemSymbol == nil)
}

@MainActor @Test func barGlyphPreviewRejectsRelaunchAmbiguityAndOversize() throws {
  let cache = BarGlyphCache()
  let start = Date()
  func item(_ time: Date, pending: Bool = false) -> Target {
    Target(pid: 9, name: "应用", detail: "", appOnly: pending, bundle: "test.app", launched: time)
  }
  func bitmap(_ size: Int) throws -> CGImage {
    try #require(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
  }
  let old = item(start), pending = item(start, pending: true), fresh = item(start)
  let images = [old.id: try bitmap(48)]
  cache.replace([old], images: images)
  #expect(cache.preview([pending])[pending.id]?.width == 48)
  #expect(cache.preview([fresh])[fresh.id]?.width == 48)
  #expect(cache.preview([item(start.addingTimeInterval(1))]).isEmpty)
  #expect(cache.preview([old, fresh]).isEmpty)
  cache.replace([old, fresh], images: images)
  #expect(cache.preview([pending]).isEmpty)
  cache.replace([old], images: [old.id: try bitmap(512)])
  #expect(cache.preview([pending]).isEmpty)
  cache.replace([old], images: images)
  cache.clear()
  #expect(cache.preview([pending]).isEmpty)
}

@MainActor @Test func barGlyphAppIconAvailableBeforeScanAndAfterReentry() throws {
  guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first,
    let launch = app.processStartDate else { return }
  let icons = BarGroupIcons()
  func row(_ date: Date) -> Target {
    Target(pid: app.processIdentifier, name: "Finder", detail: "", appOnly: true,
      bundle: "com.apple.finder", launched: date)
  }
  let first = try #require(icons.icon(for: row(launch)))
  #expect(first.size == NSSize(width: 20, height: 20))
  #expect(icons.icon(for: row(launch)) === first)
  #expect(icons.icon(for: row(launch.addingTimeInterval(1))) == nil)
}
